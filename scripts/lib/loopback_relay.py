#!/usr/bin/env python3
"""Relay bytes between a unix socket and a loopback TCP port, either way round.

A unix socket crosses network namespaces and a TCP port does not, so
`scripts/netns-run.sh` runs one of these on each side to reach the local Postgres
from a namespace that holds only `lo` (#1319).

    loopback_relay.py <listen> <target>

Each end is `unix:<path>` or `tcp:127.0.0.1:<port>`; no other address is taken.
Prints `listening` once it accepts connections, and runs until it is killed.
"""

import asyncio
import re
import sys

CHUNK_BYTES = 65536
LOOPBACK = "127.0.0.1"
TCP_END = re.compile(r"tcp:127\.0\.0\.1:(\d{1,5})")
USAGE_STATUS = 2

type Streams = tuple[asyncio.StreamReader, asyncio.StreamWriter]


def split_end(end: str) -> tuple[str, int]:
    """The unix path, or an empty path and the loopback port."""
    if end.startswith("unix:/"):
        return end.removeprefix("unix:"), 0
    match = TCP_END.fullmatch(end)
    if match is None:
        raise ValueError(f"not unix:<absolute path> or tcp:{LOOPBACK}:<port>: {end}")
    return "", int(match.group(1))


async def connect(end: str) -> Streams:
    path, port = split_end(end)
    if path:
        return await asyncio.open_unix_connection(path)
    return await asyncio.open_connection(LOOPBACK, port)


async def pump(reader: asyncio.StreamReader, writer: asyncio.StreamWriter) -> None:
    """Copy until the reader ends, then pass the end of the stream on."""
    while chunk := await reader.read(CHUNK_BYTES):
        writer.write(chunk)
        await writer.drain()
    writer.write_eof()


async def serve(listen: str, target: str) -> None:
    async def handle(
        near_in: asyncio.StreamReader, near_out: asyncio.StreamWriter
    ) -> None:
        try:
            far_in, far_out = await connect(target)
        except OSError as error:
            print(f"loopback_relay: target refused: {error.strerror}", file=sys.stderr)
            near_out.close()
            return
        try:
            await asyncio.gather(pump(near_in, far_out), pump(far_in, near_out))
        except ConnectionError:
            pass  # either side hung up; both are closed below
        finally:
            far_out.close()
            near_out.close()

    path, port = split_end(listen)
    if path:
        server = await asyncio.start_unix_server(handle, path)
    else:
        server = await asyncio.start_server(handle, LOOPBACK, port)
    print("listening", flush=True)
    async with server:
        await server.serve_forever()


def main() -> int:
    if len(sys.argv) != 3:
        print("usage: loopback_relay.py <listen> <target>", file=sys.stderr)
        return USAGE_STATUS
    listen, target = sys.argv[1:]
    try:
        split_end(listen)
        split_end(target)
    except ValueError as error:
        print(f"loopback_relay: {error}", file=sys.stderr)
        return USAGE_STATUS
    asyncio.run(serve(listen, target))
    return 0


if __name__ == "__main__":
    sys.exit(main())
