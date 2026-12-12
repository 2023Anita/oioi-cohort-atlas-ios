#!/usr/bin/env python3
"""TestFlight INTERNAL testing setup and status for OiOi Cohort Atlas via the App Store Connect API.

Runs in GitHub Actions with secrets ASC_KEY_ID / ASC_ISSUER_ID / ASC_KEY_P8 (base64 or PEM).
Steps (argv, comma separated):
  group   ensure the internal group "Internal" (all builds, automatic) with tester INTERNAL_TESTER
  status  print the latest builds, their processing / internal-testing state, and add the newest
          VALID build to the internal group if it is not there yet
Never submits anything for review and never touches external testing.
"""
import base64, json, os, sys, time
import jwt, requests

API = "https://api.appstoreconnect.apple.com"
BUNDLE_ID = "com.oioiacademy.cohortatlas"
GROUP_NAME = "Internal"
TESTER = {"email": os.environ.get("INTERNAL_TESTER", "524607986@qq.com"), "firstName": "Lixin", "lastName": "Yin"}


def token():
    p8 = os.environ["ASC_KEY_P8"]
    if "BEGIN PRIVATE KEY" not in p8:
        p8 = base64.b64decode(p8).decode()
    now = int(time.time())
    return jwt.encode({"iss": os.environ["ASC_ISSUER_ID"], "iat": now, "exp": now + 1100, "aud": "appstoreconnect-v1"},
                      p8, algorithm="ES256", headers={"kid": os.environ["ASC_KEY_ID"], "typ": "JWT"})


S = requests.Session()
S.headers["Authorization"] = "Bearer " + token()


def call(method, path, body=None, ok=(200, 201, 204)):
    r = S.request(method, API + path, json=body)
    if r.status_code not in ok:
        print(f"ERROR {method} {path} -> {r.status_code}: {r.text[:1200]}")
        return None
    return r.json() if r.text else {}


def app_id():
    d = call("GET", f"/v1/apps?filter[bundleId]={BUNDLE_ID}")
    if not d or not d["data"]:
        sys.exit(f"App with bundle id {BUNDLE_ID} not found in App Store Connect")
    a = d["data"][0]
    print(f"App {a['attributes']['name']} id={a['id']}")
    return a["id"]


def internal_group(aid, create=True):
    groups = call("GET", f"/v1/apps/{aid}/betaGroups?limit=50")["data"]
    for g in groups:
        if g["attributes"]["name"] == GROUP_NAME and g["attributes"].get("isInternalGroup"):
            return g
    if not create:
        return None
    res = call("POST", "/v1/betaGroups", {"data": {"type": "betaGroups",
               "attributes": {"name": GROUP_NAME, "isInternalGroup": True, "hasAccessToAllBuilds": True},
               "relationships": {"app": {"data": {"type": "apps", "id": aid}}}}})
    if res:
        print(f"Created internal group {GROUP_NAME} id={res['data']['id']}")
        return res["data"]
    sys.exit("Could not create the internal group")


def step_group(aid):
    g = internal_group(aid)
    gid = g["id"]
    print(f"Group {GROUP_NAME} id={gid} attrs={json.dumps(g['attributes'])}")
    if not g["attributes"].get("hasAccessToAllBuilds"):
        call("PATCH", f"/v1/betaGroups/{gid}", {"data": {"type": "betaGroups", "id": gid,
                                                         "attributes": {"hasAccessToAllBuilds": True}}})
    members = call("GET", f"/v1/betaGroups/{gid}/betaTesters?limit=200")["data"]
    if any(m["attributes"].get("email", "").lower() == TESTER["email"].lower() for m in members):
        print(f"Tester {TESTER['email']} already in {GROUP_NAME}")
        return
    existing = call("GET", f"/v1/betaTesters?filter[email]={TESTER['email']}&limit=5")
    if existing and existing["data"]:
        tid = existing["data"][0]["id"]
        if call("POST", f"/v1/betaGroups/{gid}/relationships/betaTesters", {"data": [{"type": "betaTesters", "id": tid}]}) is not None:
            print(f"Added existing tester {TESTER['email']} ({tid}) to {GROUP_NAME}")
            return
        print("Adding the existing tester record failed; trying to create the tester in the group")
    res = call("POST", "/v1/betaTesters", {"data": {"type": "betaTesters", "attributes": TESTER,
               "relationships": {"betaGroups": {"data": [{"type": "betaGroups", "id": gid}]}}}})
    if res:
        print(f"Created tester {TESTER['email']} in {GROUP_NAME}")
    else:
        print(f"::warning::Could not add {TESTER['email']} to {GROUP_NAME} via the API (internal testers must be "
              f"App Store Connect users); add them in App Store Connect → TestFlight → {GROUP_NAME}.")


def step_status(aid):
    builds = call("GET", f"/v1/builds?filter[app]={aid}&sort=-uploadedDate&limit=5&include=preReleaseVersion,buildBetaDetail")
    if not builds or not builds["data"]:
        print("No builds yet")
        return
    inc = {(i["type"], i["id"]): i for i in builds.get("included", [])}
    g = internal_group(aid, create=False)
    in_group = set()
    if g:
        in_group = {b["id"] for b in call("GET", f"/v1/betaGroups/{g['id']}/builds?limit=50")["data"]}
    for b in builds["data"]:
        a = b["attributes"]
        pv = inc.get(("preReleaseVersions", (b["relationships"]["preReleaseVersion"].get("data") or {}).get("id")), {})
        bd = inc.get(("buildBetaDetails", (b["relationships"]["buildBetaDetail"].get("data") or {}).get("id")), {})
        print(f"Build {pv.get('attributes', {}).get('version')} ({a['version']}) id={b['id']} "
              f"processing={a['processingState']} uploaded={a['uploadedDate']} "
              f"internal={bd.get('attributes', {}).get('internalBuildState')} "
              f"external={bd.get('attributes', {}).get('externalBuildState')} inGroup={b['id'] in in_group}")
    newest = builds["data"][0]
    if g and newest["attributes"]["processingState"] == "VALID" and newest["id"] not in in_group:
        call("POST", f"/v1/betaGroups/{g['id']}/relationships/builds", {"data": [{"type": "builds", "id": newest["id"]}]})
        print(f"Added build {newest['id']} to {GROUP_NAME}")


def step_invite(aid):
    """Re-send the TestFlight invitation for this app (e.g. after the tester tapped Stop Testing)."""
    g = internal_group(aid, create=False)
    members = call("GET", f"/v1/betaGroups/{g['id']}/betaTesters?limit=200")["data"]
    ms = [m for m in members if m["attributes"].get("email", "").lower() == TESTER["email"].lower()]
    if not ms:
        print("Tester not in group"); return
    t = ms[0]
    print(f"Tester {t['id']} attrs={json.dumps(t['attributes'])}")
    res = call("POST", "/v1/betaTesterInvitations", {"data": {"type": "betaTesterInvitations", "relationships": {
        "app": {"data": {"type": "apps", "id": aid}}, "betaTester": {"data": {"type": "betaTesters", "id": t["id"]}}}}})
    print("Invitation sent" if res is not None else "Invitation failed")


if __name__ == "__main__":
    steps = (sys.argv[1] if len(sys.argv) > 1 else "group,status").split(",")
    aid = app_id()
    for s in steps:
        print(f"== {s}")
        {"group": step_group, "status": step_status, "invite": step_invite}[s.strip()](aid)
