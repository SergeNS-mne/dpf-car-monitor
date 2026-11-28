"""One documented read-only soot DID candidate; no arbitrary DID input.

Source: https://www.fullfatrr.com/forum/post671850.html
The source captured Car Scanner ATSH7E0 / 22042C for a 2011 L322 4.4.
Compatibility and grams scaling on this L494 remain unverified.
"""

import sys
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parent))
import adapter_probe as lab

SOURCE = "https://www.fullfatrr.com/forum/post671850.html"


def main():
    lab.PLANS["soot_candidate"] = lab.INFO + ("ATH1", "ATSH7E0", "22042C")
    original_query = lab.ELMLink.query

    async def query(link, cmd):
        reply = await original_query(link, cmd)
        if cmd == "22042C":
            link.journal.record("documented_did_candidate", cmd=cmd, source=SOURCE,
                                source_vehicle="L322 2011 4.4 V8", target_compatibility="unverified",
                                raw=reply, unit="unverified", scale="unverified")
            payload = lab.engine_payload(reply, cmd)
            data = payload[3:]
            link.journal.record("did_positive", cmd=cmd, ecu="7E8", data_hex=data.hex().upper(),
                                unsigned_integer=int.from_bytes(data, "big"), unit="unverified")
            print("DID 042C positive data: " + data.hex().upper() + "; units/scaling unverified", flush=True)
        return reply

    lab.ELMLink.query = query
    sys.argv = ["adapter_probe.py", "soot_candidate", *sys.argv[1:]]
    lab.main()


if __name__ == "__main__":
    main()
