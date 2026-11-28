"""Offline integration tests against the image's actual OpenAI SDK."""

import asyncio
import json
import unittest
from unittest import mock

import httpx
import openai
from openai import AsyncOpenAI
from openai.resources.chat.completions import AsyncCompletions

import pareto_stream


def chunk(delta=None, finish=None, usage=None):
    data = {
        "id": "chatcmpl-fixture", "object": "chat.completion.chunk",
        "created": 1, "model": "deepseek/deepseek-v4.1-flash",
        "choices": [] if usage else [{
            "index": 0, "delta": delta or {}, "finish_reason": finish,
        }],
    }
    if usage:
        data["usage"] = usage
    return data


def event(data):
    return ("data: " + json.dumps(data) + "\n\n").encode()


class TrackedStream(httpx.AsyncByteStream):
    def __init__(self, events, block=False):
        self.events = events
        self.block = block
        self.closed = False

    async def __aiter__(self):
        for data in self.events:
            yield data
        if self.block:
            await asyncio.Event().wait()

    async def aclose(self):
        self.closed = True


class ParetoStreamTests(unittest.IsolatedAsyncioTestCase):
    @classmethod
    def setUpClass(cls):
        pareto_stream.install()

    def client(self, stream=None, base_url="https://api.paretoinference.com/v1"):
        self.requests = []
        self.stream = stream

        def handle(request):
            self.requests.append(json.loads(request.content))
            if stream is not None:
                return httpx.Response(200, headers={"content-type": "text/event-stream"},
                                      stream=stream)
            return httpx.Response(200, json={
                "id": "chatcmpl-fixture", "object": "chat.completion",
                "created": 1, "model": "fixture", "choices": [{
                    "index": 0, "message": {"role": "assistant", "content": "ok"},
                    "finish_reason": "stop",
                }],
            })

        return AsyncOpenAI(
            api_key="fixture-key", base_url=base_url, max_retries=0,
            http_client=httpx.AsyncClient(transport=httpx.MockTransport(handle)),
        )

    async def complete(self, client, **kwargs):
        return await client.chat.completions.create(
            model="deepseek/deepseek-v4.1-flash",
            messages=[{"role": "user", "content": "Synthetic fixture"}], **kwargs,
        )

    async def test_accumulates_split_json_and_preserves_usage(self):
        usage = {"prompt_tokens": 12, "completion_tokens": 7, "total_tokens": 19,
                 "prompt_tokens_details": {"cached_tokens": 4},
                 "completion_tokens_details": {"reasoning_tokens": 0}}
        stream = TrackedStream([
            event(chunk({"role": "assistant", "content": '{"status":'})),
            event(chunk({"content": '"ok"}'})),
            event(chunk(finish="stop")), event(chunk(usage=usage)),
            b"data: [DONE]\n\n",
        ])
        async with self.client(stream) as client:
            result = await self.complete(
                client, response_format={"type": "json_object"},
                reasoning_effort="none", max_tokens=128,
            )
            self.assertTrue(stream.closed)
        self.assertEqual(json.loads(result.choices[0].message.content), {"status": "ok"})
        self.assertEqual(result.usage.model_dump(exclude_none=True), usage)
        self.assertTrue(self.requests[0]["stream"])
        self.assertTrue(self.requests[0]["stream_options"]["include_usage"])
        self.assertEqual(self.requests[0]["reasoning_effort"], "none")
        self.assertEqual(self.requests[0]["response_format"], {"type": "json_object"})

    async def test_accumulates_tool_arguments_without_requiring_strict_tools(self):
        tool = {"type": "function", "function": {
            "name": "lookup", "parameters": {"type": "object",
                "properties": {"query": {"type": "string"}}}}}
        stream = TrackedStream([
            event(chunk({"role": "assistant", "tool_calls": [{
                "index": 0, "id": "call-fixture", "type": "function",
                "function": {"name": "lookup", "arguments": '{"query":'},
            }]})),
            event(chunk({"tool_calls": [{"index": 0,
                "function": {"arguments": '"fixture"}'}}]})),
            event(chunk(finish="tool_calls")), b"data: [DONE]\n\n",
        ])
        async with self.client(stream) as client:
            result = await self.complete(client, tools=[tool])
            self.assertTrue(stream.closed)
        call = result.choices[0].message.tool_calls[0]
        self.assertEqual((call.id, call.function.name), ("call-fixture", "lookup"))
        self.assertEqual(json.loads(call.function.arguments), {"query": "fixture"})
        self.assertEqual(self.requests[0]["tools"], [tool])

    async def test_rejects_incomplete_and_empty_streams(self):
        for events in (
            [event(chunk({"content": "partial"})), b"data: [DONE]\n\n"],
            [b"data: [DONE]\n\n"],
        ):
            with self.subTest(events=events):
                stream = TrackedStream(events)
                async with self.client(stream) as client:
                    with self.assertRaises(openai.APIConnectionError):
                        await self.complete(client)
                    self.assertTrue(stream.closed)

    async def test_propagates_upstream_stream_errors(self):
        stream = TrackedStream([event({"error": {
            "message": "fixture upstream error", "type": "server_error",
        }})])
        async with self.client(stream) as client:
            with self.assertRaises(openai.APIError):
                await self.complete(client)
            self.assertTrue(stream.closed)

    async def test_cancellation_closes_upstream_connection(self):
        stream = TrackedStream([event(chunk({"content": "partial"}))], block=True)
        async with self.client(stream) as client:
            with self.assertRaises(TimeoutError):
                await asyncio.wait_for(self.complete(client), timeout=0.05)
            self.assertTrue(stream.closed)

    async def test_other_endpoints_are_not_adapted(self):
        for base in (
            "https://api.deepseek.com/v1",
            "https://api.paretoinference.com.invalid/v1",
            "https://api.paretoinference.com/other",
        ):
            async with self.client(base_url=base) as client:
                result = await self.complete(client)
                self.assertEqual(result.choices[0].message.content, "ok")
                self.assertNotIn("stream", self.requests[0])

    async def test_existing_stream_callers_are_unchanged(self):
        stream = TrackedStream([
            event(chunk({"content": "ok"}, finish="stop")),
            b"data: [DONE]\n\n",
        ])
        async with self.client(stream) as client:
            result = await self.complete(client, stream=True)
            async with result:
                parts = [part async for part in result]
            self.assertEqual(parts[0].choices[0].delta.content, "ok")
            self.assertNotIn("stream_options", self.requests[0])

    async def test_install_is_idempotent_and_sdk_drift_is_rejected(self):
        installed = AsyncCompletions.create
        pareto_stream.install()
        self.assertIs(AsyncCompletions.create, installed)
        with mock.patch.object(pareto_stream, "version", return_value="future"):
            with self.assertRaisesRegex(RuntimeError, "Review"):
                pareto_stream.install()


if __name__ == "__main__":
    unittest.main(verbosity=2)
