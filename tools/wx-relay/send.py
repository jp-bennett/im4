"""Sends wx-relay messages through a Meshtastic node.

Reads one JSON request per line on stdin and answers with one JSON line:
  {"text": "..."}                                  -> {"id": packet id}
  {"media": base64, "portnum": 80, "replyId": id}  -> {"id": packet id}
Usage: send.py [--port /dev/ttyUSB0 | --host 192.168.1.5] [--channel N]
"""
import argparse
import base64
import json
import sys
import time

import meshtastic.serial_interface
import meshtastic.tcp_interface


def main():
    parser = argparse.ArgumentParser()
    parser.add_argument("--port")
    parser.add_argument("--host")
    parser.add_argument("--channel", type=int, default=0)
    args = parser.parse_args()
    if args.host:
        node = meshtastic.tcp_interface.TCPInterface(hostname=args.host, noNodes=True)
    else:
        node = meshtastic.serial_interface.SerialInterface(devPath=args.port, noNodes=True)
    last_text = 0.0
    try:
        for line in sys.stdin:
            request = json.loads(line)
            try:
                if "text" in request:
                    # The node refuses a second text from the same client within 2 s (RATE_LIMIT_EXCEEDED)
                    time.sleep(max(0.0, last_text + 2.5 - time.monotonic()))
                    last_text = time.monotonic()
                    packet = node.sendText(request["text"], channelIndex=args.channel)
                else:
                    packet = node.sendData(
                        base64.b64decode(request["media"]),
                        portNum=request["portnum"],
                        channelIndex=args.channel,
                        replyId=request.get("replyId"),
                    )
                reply = {"id": packet.id}
            except Exception as error:  # report and keep serving
                reply = {"error": str(error)}
            print(json.dumps(reply), flush=True)
    finally:
        node.close()


if __name__ == "__main__":
    main()
