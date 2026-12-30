"""Asks App Store Connect whether everything is ready for an upload: registers the app's identifier if it is not there yet
and checks that the app record exists. Uses only python and openssl. Prints no keys, names or addresses.
Environment: ASC_KEY_ID, ASC_ISSUER_ID, KEY_FILE (path of the .p8). Argument: the bundle identifier."""
import base64, json, os, subprocess, sys, time, urllib.error, urllib.parse, urllib.request

API = "https://api.appstoreconnect.apple.com/v1/"
b64 = lambda b: base64.urlsafe_b64encode(b).rstrip(b"=")


def token():
    now = int(time.time())
    head = {"alg": "ES256", "kid": os.environ["ASC_KEY_ID"].strip(), "typ": "JWT"}
    body = {"iss": os.environ["ASC_ISSUER_ID"].strip(), "iat": now - 30, "exp": now + 600, "aud": "appstoreconnect-v1"}
    text = b64(json.dumps(head).encode()) + b"." + b64(json.dumps(body).encode())
    r = subprocess.run(["openssl", "dgst", "-sha256", "-sign", os.environ["KEY_FILE"]], input=text, capture_output=True)
    if r.returncode:
        sys.exit("::error::ASC_KEY_P8 is not a valid key: paste the whole .p8 file, with the BEGIN and END lines")
    der, out, at = r.stdout, b"", 2  # SEQUENCE { INTEGER r, INTEGER s } -> r | s, 32 bytes each
    for _ in range(2):
        n = der[at + 1]
        out += der[at + 2:at + 2 + n].lstrip(b"\0").rjust(32, b"\0")
        at += 2 + n
    return (text + b"." + b64(out)).decode()


def call(path, data=None):
    req = urllib.request.Request(API + path, json.dumps(data).encode() if data else None,
                                 {"Authorization": "Bearer " + TOKEN, "Content-Type": "application/json"})
    try:
        with urllib.request.urlopen(req, timeout=60) as r:
            return json.load(r)
    except urllib.error.HTTPError as e:
        try:
            errs = json.load(e).get("errors", [])
        except ValueError:
            errs = []
        for x in errs:
            print("::error::Apple %s %s: %s" % (e.code, x.get("code"), x.get("title")))
        if e.code == 401:
            print("::error::Apple does not accept the key: check ASC_KEY_ID, ASC_ISSUER_ID and ASC_KEY_P8")
        sys.exit("::error::App Store Connect answered %s" % e.code)


if __name__ == "__main__":
    bundle = sys.argv[1]
    TOKEN = token()
    q = urllib.parse.urlencode({"filter[identifier]": bundle, "limit": 200})
    if not any(x["attributes"]["identifier"] == bundle for x in call("bundleIds?" + q)["data"]):
        call("bundleIds", {"data": {"type": "bundleIds", "attributes": {"identifier": bundle, "name": "NextView", "platform": "IOS"}}})
        print("The identifier was registered.")
    q = urllib.parse.urlencode({"filter[bundleId]": bundle})
    if not any(x["attributes"]["bundleId"] == bundle for x in call("apps?" + q)["data"]):
        sys.exit("::error::There is no app record yet: App Store Connect > Apps > + > New App, bundle ID " + bundle)
    print("App Store Connect is ready.")
