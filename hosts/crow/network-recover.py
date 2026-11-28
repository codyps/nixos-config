"""Retry only failed, connected host interfaces; preserve all other links."""

import json
import subprocess
import sys


HOST_INTERFACES = ("enp3s0", "wlp6s0")


def recover(networkctl):
    try:
        result = subprocess.run(
            [networkctl, "--json=short", "--no-pager", "list"],
            check=True, capture_output=True, text=True, timeout=10,
        )
        interfaces = json.loads(result.stdout)["Interfaces"]
        if not isinstance(interfaces, list) or not all(
            isinstance(link, dict) and isinstance(link.get("Name"), str)
            for link in interfaces
        ):
            raise ValueError("invalid interface list")
    except (OSError, subprocess.SubprocessError, ValueError, KeyError, TypeError) as error:
        print(f"Cannot read networkd state: {error}", file=sys.stderr, flush=True)
        return 1

    links = {link["Name"]: link for link in interfaces}
    failed = False
    for name in HOST_INTERFACES:
        link = links.get(name, {})
        if link.get("AdministrativeState") != "failed":
            continue
        # An unplugged cable or an unassociated Wi-Fi station needs no retry.
        if link.get("CarrierState") != "carrier":
            continue
        print(f"Retrying failed host interface {name}", flush=True)
        try:
            subprocess.run(
                [networkctl, "reconfigure", name],
                check=True, capture_output=True, text=True, timeout=20,
            )
        except (OSError, subprocess.SubprocessError) as error:
            print(f"Cannot reconfigure {name}: {error}", file=sys.stderr, flush=True)
            failed = True
        # DHCP/RA completes asynchronously. The next timer pass checks again.
    return int(failed)


if __name__ == "__main__":
    if len(sys.argv) != 2:
        sys.exit("usage: network-recover.py /absolute/path/to/networkctl")
    sys.exit(recover(sys.argv[1]))
