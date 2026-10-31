import base64
import csv
import hashlib
import hmac
import json
import sys
import time
import uuid


def b64(data):
    return base64.urlsafe_b64encode(data).rstrip(b"=")


def main():
    if len(sys.argv) != 4:
        raise SystemExit("usage: jmeter_tokens.py <secret> <users.tsv> <tokens.csv>")
    secret = sys.argv[1].encode("utf-8")
    header = b64(json.dumps({"alg": "HS256"}, separators=(",", ":")).encode("utf-8"))
    now = int(time.time())
    with open(sys.argv[2], "r", encoding="utf-8") as source, \
            open(sys.argv[3], "w", encoding="utf-8", newline="") as target:
        reader = csv.reader(source, delimiter="\t")
        writer = csv.writer(target, lineterminator="\n")
        writer.writerow(["token"])
        count = 0
        for row in reader:
            if len(row) < 2:
                continue
            user_id, student_no = row[0].strip(), row[1].strip()
            payload = {
                "iss": "seatflow",
                "sub": user_id,
                "jti": str(uuid.uuid4()),
                "studentNo": student_no,
                "role": 0,
                "iat": now,
                "exp": now + 7200,
            }
            body = b64(json.dumps(payload, separators=(",", ":")).encode("utf-8"))
            signing_input = header + b"." + body
            signature = b64(hmac.new(secret, signing_input, hashlib.sha256).digest())
            writer.writerow([(signing_input + b"." + signature).decode("ascii")])
            count += 1
    print(count)


if __name__ == "__main__":
    main()
