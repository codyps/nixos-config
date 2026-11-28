"""Collect Pareto's required streams for Hindsight's completed-response API.

The image pins OpenAI SDK 2.24.0. Only Pareto's exact /v1 endpoint is adapted;
all other providers and callers already requesting a stream are unchanged.
"""

from functools import wraps
from importlib.metadata import version

from openai import APIConnectionError
from openai.lib.streaming.chat import ChatCompletionStreamState
from openai.resources.chat.completions import AsyncCompletions


def install():
    if version("openai") != "2.24.0":
        raise RuntimeError("Review the Pareto stream adapter before changing OpenAI SDK")
    if getattr(AsyncCompletions.create, "_crow_pareto_stream", False):
        return

    original = AsyncCompletions.create

    @wraps(original)
    async def create(self, *args, **kwargs):
        url = self._client.base_url
        if (
            url.host != "api.paretoinference.com"
            or url.path.rstrip("/") != "/v1"
            or kwargs.get("stream")
        ):
            return await original(self, *args, **kwargs)

        params = dict(kwargs)
        params["stream"] = True
        params["stream_options"] = {
            **(params.get("stream_options") or {}),
            "include_usage": True,
        }
        stream = await original(self, *args, **params)
        state = ChatCompletionStreamState()
        saw_choice = False
        try:
            async for chunk in stream:
                saw_choice = saw_choice or bool(chunk.choices)
                state.handle_chunk(chunk)
        finally:
            await stream.close()

        if not saw_choice:
            raise APIConnectionError(
                message="Pareto stream ended without a completion",
                request=stream.response.request,
            )
        completion = state.get_final_completion()
        if not completion.choices or any(
            choice.finish_reason is None for choice in completion.choices
        ):
            raise APIConnectionError(
                message="Pareto stream ended with an incomplete completion",
                request=stream.response.request,
            )
        return completion

    create._crow_pareto_stream = True
    AsyncCompletions.create = create
