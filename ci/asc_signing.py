#!/usr/bin/env python3
"""
توقيع تطبيق الآيفون للنشر بدون جهاز Mac ولا آيفون مسجّل:
ينشئ عبر App Store Connect API شهادة توزيع (Apple Distribution) وملف تعريف App Store،
ويثبّتهما على جهاز البناء (GitHub Actions). يحتفظ بشهادتين على الأكثر في الحساب.

المتغيرات المطلوبة: ASC_KEY_ID, ASC_ISSUER_ID, ASC_KEY_PATH, BUNDLE_ID, PROFILE_NAME, RUNNER_TEMP
"""
import base64
import json
import os
import subprocess
import sys
import time
import urllib.error
import urllib.parse
import urllib.request

import jwt  # PyJWT + cryptography

API = "https://api.appstoreconnect.apple.com/v1"
KEY_ID = os.environ["ASC_KEY_ID"]
ISSUER = os.environ["ASC_ISSUER_ID"]
KEY_PATH = os.environ["ASC_KEY_PATH"]
BUNDLE_ID = os.environ.get("BUNDLE_ID", "com.formationathome.teacher")
PROFILE_NAME = os.environ.get("PROFILE_NAME", "FAH CI AppStore")
TMP = os.environ.get("RUNNER_TEMP", "/tmp")
KEYCHAIN = os.path.join(TMP, "fah-signing.keychain-db")
KC_PASS = "fah-ci-" + str(int(time.time()))


def token():
    with open(KEY_PATH) as f:
        key = f.read()
    now = int(time.time())
    return jwt.encode({"iss": ISSUER, "iat": now, "exp": now + 1100, "aud": "appstoreconnect-v1"},
                      key, algorithm="ES256", headers={"kid": KEY_ID, "typ": "JWT"})


def api(method, path, body=None):
    url = path if path.startswith("http") else API + path
    data = json.dumps(body).encode() if body is not None else None
    req = urllib.request.Request(url, data=data, method=method, headers={
        "Authorization": "Bearer " + token(), "Content-Type": "application/json"})
    try:
        with urllib.request.urlopen(req) as r:
            raw = r.read()
            return json.loads(raw) if raw else {}
    except urllib.error.HTTPError as e:
        print(f"::error::App Store Connect API {method} {path} -> {e.code}: {e.read().decode()[:800]}")
        sys.exit(1)


def sh(*args, **kw):
    print("+", " ".join(a if "pass" not in a else "***" for a in args))
    return subprocess.run(args, check=True, **kw)


def main():
    # 1) معرّف التطبيق
    b = api("GET", "/bundleIds?" + urllib.parse.urlencode({"filter[identifier]": BUNDLE_ID, "limit": 5}))
    ids = [x for x in b.get("data", []) if x["attributes"]["identifier"] == BUNDLE_ID]
    if not ids:
        print(f"::error::Bundle ID {BUNDLE_ID} is not registered")
        sys.exit(1)
    bundle_rid = ids[0]["id"]

    # 2) الإبقاء على شهادة توزيع واحدة قديمة على الأكثر (حد Apple صغير)
    certs = api("GET", "/certificates?" + urllib.parse.urlencode(
        {"filter[certificateType]": "DISTRIBUTION,IOS_DISTRIBUTION", "limit": 200}))["data"]
    certs.sort(key=lambda c: c["attributes"].get("expirationDate", ""))
    while len(certs) >= 2:
        old = certs.pop(0)
        print("Revoking old distribution certificate", old["id"])
        api("DELETE", f"/certificates/{old['id']}")

    # 3) مفتاح وطلب شهادة جديدين
    key = os.path.join(TMP, "dist.key")
    csr = os.path.join(TMP, "dist.csr")
    sh("openssl", "req", "-new", "-newkey", "rsa:2048", "-nodes", "-keyout", key,
       "-subj", "/CN=Formation At Home CI/emailAddress=ci@formationathome.com", "-out", csr)
    with open(csr) as f:
        csr_pem = f.read()
    cert = api("POST", "/certificates", {"data": {"type": "certificates", "attributes": {
        "csrContent": csr_pem, "certificateType": "DISTRIBUTION"}}})["data"]
    der = base64.b64decode(cert["attributes"]["certificateContent"])
    cer = os.path.join(TMP, "dist.cer")
    with open(cer, "wb") as f:
        f.write(der)
    pem = os.path.join(TMP, "dist.pem")
    sh("openssl", "x509", "-inform", "DER", "-in", cer, "-out", pem)
    p12 = os.path.join(TMP, "dist.p12")
    sh("/usr/bin/openssl", "pkcs12", "-export", "-inkey", key, "-in", pem, "-out", p12, "-passout", "pass:ci")

    # 4) سلسلة مفاتيح مؤقتة
    sh("security", "create-keychain", "-p", KC_PASS, KEYCHAIN)
    sh("security", "set-keychain-settings", "-lut", "21600", KEYCHAIN)
    sh("security", "unlock-keychain", "-p", KC_PASS, KEYCHAIN)
    sh("security", "import", p12, "-P", "ci", "-A", "-t", "cert", "-f", "pkcs12", "-k", KEYCHAIN)
    sh("security", "set-key-partition-list", "-S", "apple-tool:,apple:,codesign:", "-s", "-k", KC_PASS, KEYCHAIN,
       stdout=subprocess.DEVNULL)
    existing = subprocess.run(["security", "list-keychains", "-d", "user"], capture_output=True, text=True).stdout
    paths = [p.strip().strip('"') for p in existing.split()]
    sh("security", "list-keychains", "-d", "user", "-s", KEYCHAIN, *paths)
    # شهادة Apple الوسيطة (WWDR G3) للتحقق من السلسلة
    wwdr = os.path.join(TMP, "AppleWWDRCAG3.cer")
    urllib.request.urlretrieve("https://www.apple.com/certificateauthority/AppleWWDRCAG3.cer", wwdr)
    subprocess.run(["security", "import", wwdr, "-k", KEYCHAIN, "-A"], check=False)

    # 5) ملف تعريف App Store (نحذف القديم بنفس الاسم)
    old = api("GET", "/profiles?" + urllib.parse.urlencode({"filter[name]": PROFILE_NAME, "limit": 20}))["data"]
    for p in old:
        print("Deleting old profile", p["id"])
        api("DELETE", f"/profiles/{p['id']}")
    prof = api("POST", "/profiles", {"data": {"type": "profiles",
        "attributes": {"name": PROFILE_NAME, "profileType": "IOS_APP_STORE"},
        "relationships": {
            "bundleId": {"data": {"type": "bundleIds", "id": bundle_rid}},
            "certificates": {"data": [{"type": "certificates", "id": cert["id"]}]}}}})["data"]
    content = base64.b64decode(prof["attributes"]["profileContent"])
    uuid = prof["attributes"]["uuid"]
    for d in ("~/Library/MobileDevice/Provisioning Profiles", "~/Library/Developer/Xcode/UserData/Provisioning Profiles"):
        d = os.path.expanduser(d)
        os.makedirs(d, exist_ok=True)
        with open(os.path.join(d, uuid + ".mobileprovision"), "wb") as f:
            f.write(content)
    print(f"Installed profile '{PROFILE_NAME}' ({uuid}) and distribution certificate {cert['id']}")
    sh("security", "find-identity", "-v", "-p", "codesigning", KEYCHAIN)


if __name__ == "__main__":
    main()
