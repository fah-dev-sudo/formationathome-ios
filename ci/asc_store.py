#!/usr/bin/env python3
"""
تجهيز صفحة التطبيق في App Store عبر App Store Connect API:
رقم الإصدار، النصوص (العربية)، الروابط، الفئة، صور الشاشة، وربط آخر بناء جاهز.
(تصنيف العمر والخصوصية والسعر وبيانات المراجِع تُملأ من الواجهة.)
"""
import hashlib
import json
import os
import sys
import time
import urllib.error
import urllib.parse
import urllib.request

import jwt

API = "https://api.appstoreconnect.apple.com/v1"
KEY_ID = os.environ["ASC_KEY_ID"]
ISSUER = os.environ["ASC_ISSUER_ID"]
KEY_PATH = os.environ["ASC_KEY_PATH"]
BUNDLE_ID = os.environ.get("BUNDLE_ID", "com.formationathome.teacher")
HERE = os.path.dirname(os.path.abspath(__file__))
META = json.load(open(os.path.join(HERE, "store", "metadata.json"), encoding="utf-8"))
LOCALE = META["locale"]


def token():
    now = int(time.time())
    return jwt.encode({"iss": ISSUER, "iat": now, "exp": now + 1100, "aud": "appstoreconnect-v1"},
                      open(KEY_PATH).read(), algorithm="ES256", headers={"kid": KEY_ID, "typ": "JWT"})


def api(method, path, body=None, ok_codes=(200, 201, 204)):
    url = path if path.startswith("http") else API + path
    data = json.dumps(body).encode() if body is not None else None
    req = urllib.request.Request(url, data=data, method=method, headers={
        "Authorization": "Bearer " + token(), "Content-Type": "application/json"})
    try:
        with urllib.request.urlopen(req) as r:
            raw = r.read()
            return json.loads(raw) if raw else {}
    except urllib.error.HTTPError as e:
        msg = e.read().decode()[:1500]
        print(f"::error::{method} {path} -> {e.code}: {msg}")
        sys.exit(1)


def q(params):
    return "?" + urllib.parse.urlencode(params)


def main():
    app = api("GET", "/apps" + q({"filter[bundleId]": BUNDLE_ID}))["data"][0]
    app_id = app["id"]
    print("App", app_id, app["attributes"]["name"])

    # حقوق المحتوى
    api("PATCH", f"/apps/{app_id}", {"data": {"type": "apps", "id": app_id,
        "attributes": {"contentRightsDeclaration": "DOES_NOT_USE_THIRD_PARTY_CONTENT"}}})

    # الإصدار القابل للتعديل
    vers = api("GET", f"/apps/{app_id}/appStoreVersions" + q({"filter[platform]": "IOS", "limit": 10}))["data"]
    editable = [v for v in vers if v["attributes"]["appStoreState"] in
                ("PREPARE_FOR_SUBMISSION", "DEVELOPER_REJECTED", "REJECTED", "METADATA_REJECTED")]
    if editable:
        ver = editable[0]
        if ver["attributes"]["versionString"] != META["versionString"]:
            api("PATCH", f"/appStoreVersions/{ver['id']}", {"data": {"type": "appStoreVersions", "id": ver["id"],
                "attributes": {"versionString": META["versionString"]}}})
    else:
        ver = api("POST", "/appStoreVersions", {"data": {"type": "appStoreVersions",
            "attributes": {"platform": "IOS", "versionString": META["versionString"]},
            "relationships": {"app": {"data": {"type": "apps", "id": app_id}}}}})["data"]
    ver_id = ver["id"]
    print("Version", ver_id, META["versionString"])

    # نصوص الإصدار
    locs = api("GET", f"/appStoreVersions/{ver_id}/appStoreVersionLocalizations")["data"]
    loc = next((l for l in locs if l["attributes"]["locale"] == LOCALE), None)
    attrs = {k: META[k] for k in ("description", "keywords", "promotionalText", "supportUrl", "marketingUrl")}
    if loc:
        api("PATCH", f"/appStoreVersionLocalizations/{loc['id']}", {"data": {
            "type": "appStoreVersionLocalizations", "id": loc["id"], "attributes": attrs}})
    else:
        loc = api("POST", "/appStoreVersionLocalizations", {"data": {"type": "appStoreVersionLocalizations",
            "attributes": dict(attrs, locale=LOCALE),
            "relationships": {"appStoreVersion": {"data": {"type": "appStoreVersions", "id": ver_id}}}}})["data"]
    loc_id = loc["id"]

    # معلومات التطبيق: الفئة + العنوان الفرعي + سياسة الخصوصية
    infos = api("GET", f"/apps/{app_id}/appInfos")["data"]
    info = next((i for i in infos if i["attributes"].get("appStoreState") != "READY_FOR_SALE"), infos[0])
    api("PATCH", f"/appInfos/{info['id']}", {"data": {"type": "appInfos", "id": info["id"], "relationships": {
        "primaryCategory": {"data": {"type": "appCategories", "id": "EDUCATION"}}}}})
    ilocs = api("GET", f"/appInfos/{info['id']}/appInfoLocalizations")["data"]
    iloc = next((l for l in ilocs if l["attributes"]["locale"] == LOCALE), None)
    iattrs = {"subtitle": META["subtitle"], "privacyPolicyUrl": META["privacyPolicyUrl"]}
    if iloc:
        api("PATCH", f"/appInfoLocalizations/{iloc['id']}", {"data": {"type": "appInfoLocalizations",
            "id": iloc["id"], "attributes": iattrs}})
    else:
        print("::warning::No app info localization for", LOCALE)

    # صور الشاشة (iPhone 6.9/6.7 بوصة: 1290×2796)
    sets = api("GET", f"/appStoreVersionLocalizations/{loc_id}/appScreenshotSets")["data"]
    sset = next((s for s in sets if s["attributes"]["screenshotDisplayType"] == "APP_IPHONE_67"), None)
    if not sset:
        sset = api("POST", "/appScreenshotSets", {"data": {"type": "appScreenshotSets",
            "attributes": {"screenshotDisplayType": "APP_IPHONE_67"},
            "relationships": {"appStoreVersionLocalization": {"data": {
                "type": "appStoreVersionLocalizations", "id": loc_id}}}}})["data"]
    for old in api("GET", f"/appScreenshotSets/{sset['id']}/appScreenshots")["data"]:
        api("DELETE", f"/appScreenshots/{old['id']}")
    shots_dir = os.path.join(HERE, "store", "screenshots")
    for name in sorted(os.listdir(shots_dir)):
        path = os.path.join(shots_dir, name)
        data = open(path, "rb").read()
        shot = api("POST", "/appScreenshots", {"data": {"type": "appScreenshots",
            "attributes": {"fileName": name, "fileSize": len(data)},
            "relationships": {"appScreenshotSet": {"data": {"type": "appScreenshotSets", "id": sset["id"]}}}}})["data"]
        for op in shot["attributes"]["uploadOperations"]:
            part = data[op["offset"]: op["offset"] + op["length"]]
            req = urllib.request.Request(op["url"], data=part, method=op["method"],
                                         headers={h["name"]: h["value"] for h in op.get("requestHeaders", [])})
            urllib.request.urlopen(req).read()
        api("PATCH", f"/appScreenshots/{shot['id']}", {"data": {"type": "appScreenshots", "id": shot["id"],
            "attributes": {"uploaded": True, "sourceFileChecksum": hashlib.md5(data).hexdigest()}}})
        print("Uploaded screenshot", name)

    # ملاحظات المراجِع (بدون كلمة السر: تُكتب يدوياً)
    rd = api("GET", f"/appStoreVersions/{ver_id}/appStoreReviewDetail")
    rattrs = {"notes": META["reviewNotes"], "demoAccountRequired": True, "demoAccountName": "student-tester@gmail.com"}
    if rd.get("data"):
        api("PATCH", f"/appStoreReviewDetails/{rd['data']['id']}", {"data": {"type": "appStoreReviewDetails",
            "id": rd["data"]["id"], "attributes": rattrs}})
    else:
        api("POST", "/appStoreReviewDetails", {"data": {"type": "appStoreReviewDetails", "attributes": rattrs,
            "relationships": {"appStoreVersion": {"data": {"type": "appStoreVersions", "id": ver_id}}}}})

    # ربط آخر بناء جاهز
    builds = api("GET", "/builds" + q({"filter[app]": app_id, "filter[processingState]": "VALID",
                                        "sort": "-uploadedDate", "limit": 1}))["data"]
    if builds:
        b = builds[0]
        api("PATCH", f"/appStoreVersions/{ver_id}/relationships/build", {"data": {"type": "builds", "id": b["id"]}})
        print("Attached build", b["attributes"]["version"])
    else:
        print("::warning::No processed build yet")
    print("Store metadata ready.")


if __name__ == "__main__":
    main()
