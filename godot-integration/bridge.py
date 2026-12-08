"""Loopback-only protocol-v4 development bridge. No login or public deployment."""
import asyncio
import ssl
import argparse
from websockets.asyncio.server import serve

def encode_length(n):
    out = bytearray()
    while n >= 128:
        out.append((n & 127) | 128)
        n >>= 7
    out.append(n)
    return bytes(out)

async def read_frame(reader):
    n = 0
    for i in range(2):
        b = (await reader.readexactly(1))[0]
        n |= (b & 127) << (7 * i)
        if b < 128:
            if not 1 <= n <= 4096 or (i and b == 0):
                raise ValueError("Invalid server frame")
            return await reader.readexactly(n)
    raise ValueError("Invalid length")

async def main(args):
    ctx = ssl.create_default_context(cafile=args.ca)
    ctx.minimum_version = ssl.TLSVersion.TLSv1_3
    ctx.maximum_version = ssl.TLSVersion.TLSv1_3
    ctx.set_alpn_protocols(["openm2/1"])

    async def handler(ws):
        writer = None
        tasks = []
        try:
            reader, writer = await asyncio.wait_for(asyncio.open_connection(
                "127.0.0.1", args.auth_port, ssl=ctx, server_hostname="localhost"), 10)
            if writer.get_extra_info("ssl_object").selected_alpn_protocol() != "openm2/1":
                raise ValueError("Unexpected ALPN")
            async def to_server():
                async for payload in ws:
                    if not isinstance(payload, bytes) or not payload or len(payload) > 8192:
                        raise ValueError("Invalid client packet")
                    # This first milestone accepts Hello, Pong, StartSignIn only.
                    if payload[0] not in (1, 2, 27):
                        raise ValueError("Login/gameplay not enabled")
                    writer.write(encode_length(len(payload)) + payload)
                    await writer.drain()
            async def to_client():
                while True:
                    await ws.send(await read_frame(reader))
            tasks = [asyncio.create_task(to_server()), asyncio.create_task(to_client())]
            done, _ = await asyncio.wait(tasks, return_when=asyncio.FIRST_COMPLETED)
            for task in done:
                task.result()
        except (OSError, ValueError, asyncio.TimeoutError, asyncio.IncompleteReadError):
            await ws.close(code=1011, reason="Upstream connection closed")
        finally:
            for task in tasks:
                task.cancel()
            await asyncio.gather(*tasks, return_exceptions=True)
            if writer:
                writer.close()
                try:
                    await writer.wait_closed()
                except OSError:
                    pass

    async with serve(handler, "127.0.0.1", args.port, max_size=8192, max_queue=8):
        print("BRIDGE_READY", flush=True)
        await asyncio.Future()

if __name__ == "__main__":
    p = argparse.ArgumentParser()
    p.add_argument("--ca", required=True)
    p.add_argument("--port", type=int, default=8765)
    p.add_argument("--auth-port", type=int, default=11002)
    asyncio.run(main(p.parse_args()))
