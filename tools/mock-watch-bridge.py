#!/usr/bin/env python3
"""M1 mock：手表 WebSocket 桥接回声服务。
运行：python3 tools/mock-watch-bridge.py
监听 0.0.0.0:3933，收到 hello/ping 回 welcome/pong。
"""
import asyncio
import json
import time
import websockets

async def handler(ws):
    peer = ws.remote_address
    print(f"[connect] {peer}", flush=True)
    try:
        async for raw in ws:
            print(f"[recv] {peer} {raw}", flush=True)
            try:
                msg = json.loads(raw)
            except Exception:
                continue
            mtype = msg.get("type")
            if mtype == "hello":
                await ws.send(json.dumps({
                    "v": 1, "type": "welcome", "server": "mock",
                    "ts": int(time.time() * 1000)
                }, ensure_ascii=False))
            elif mtype == "ping":
                await ws.send(json.dumps({
                    "v": 1, "type": "pong", "seq": msg.get("seq"),
                    "ts": int(time.time() * 1000)
                }, ensure_ascii=False))
    except Exception as e:
        print(f"[error] {peer} {e}", flush=True)
    finally:
        print(f"[close] {peer}", flush=True)

async def main():
    async with websockets.serve(handler, "0.0.0.0", 3934):
        print("[mock] listening ws://0.0.0.0:3934", flush=True)
        await asyncio.Future()

if __name__ == "__main__":
    asyncio.run(main())
