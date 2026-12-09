"""App Store Connect automation for the TestFlight workflow.

    python scripts/asc.py prepare   # before building (runs on Linux)
    python scripts/asc.py announce  # after uploading (runs on Linux)

prepare:  registers the bundle ID if needed, looks up the Team ID, checks the
          app exists, and sets up an internal TestFlight group with every
          App Store Connect user as a tester (best effort).
announce: waits for Apple to process the build, sets "What to Test", and
          makes sure internal groups can see the build.
"""
import os
import sys
import time

import jwt
import requests

API = "https://api.appstoreconnect.apple.com/v1"
BUNDLE_ID = os.environ["BUNDLE_ID"]
GROUP_NAME = "Me (auto)"


def token() -> str:
    now = int(time.time())
    return jwt.encode(
        {"iss": os.environ["ASC_ISSUER_ID"], "iat": now, "exp": now + 15 * 60,
         "aud": "appstoreconnect-v1"},
        os.environ["ASC_KEY_P8"],
        algorithm="ES256",
        headers={"kid": os.environ["ASC_KEY_ID"], "typ": "JWT"},
    )


def call(method: str, path: str, **kwargs) -> dict:
    r = requests.request(method, API + path, timeout=30,
                         headers={"Authorization": f"Bearer {token()}"}, **kwargs)
    if r.status_code >= 400:
        raise RuntimeError(f"{method} {path} -> {r.status_code}: {r.text[:600]}")
    return r.json() if r.content else {}


def output(name: str, value: str) -> None:
    path = os.environ.get("GITHUB_OUTPUT")
    if path:
        with open(path, "a") as f:
            f.write(f"{name}={value}\n")


def warn(msg: str) -> None:
    print(f"::warning::{msg}", flush=True)


def find_app():
    apps = call("GET", "/apps", params={"filter[bundleId]": BUNDLE_ID})["data"]
    return next((a for a in apps if a["attributes"]["bundleId"] == BUNDLE_ID), None)


# ---------------------------------------------------------------- prepare

def ensure_bundle_id() -> dict:
    found = call("GET", "/bundleIds", params={"filter[identifier]": BUNDLE_ID})["data"]
    match = next((b for b in found if b["attributes"]["identifier"] == BUNDLE_ID), None)
    if match:
        print(f"Bundle ID {BUNDLE_ID} already registered")
        return match
    created = call("POST", "/bundleIds", json={"data": {
        "type": "bundleIds",
        "attributes": {"identifier": BUNDLE_ID, "name": os.environ.get("APP_NAME", "App") + " (CI)", "platform": "IOS"}}})
    print(f"Registered bundle ID {BUNDLE_ID}")
    return created["data"]


def ensure_tester_group(app_id: str) -> None:
    groups = call("GET", f"/apps/{app_id}/betaGroups")["data"]
    internal = [g for g in groups if g["attributes"].get("isInternalGroup")]
    group = next((g for g in internal if g["attributes"].get("hasAccessToAllBuilds")), None)
    if group is None and internal:
        group = internal[0]
    if group is None:
        group = call("POST", "/betaGroups", json={"data": {
            "type": "betaGroups",
            "attributes": {"name": GROUP_NAME, "isInternalGroup": True,
                           "hasAccessToAllBuilds": True},
            "relationships": {"app": {"data": {"type": "apps", "id": app_id}}}}})["data"]
        print(f"Created internal TestFlight group '{GROUP_NAME}' (automatic distribution)")
    gid = group["id"]

    existing = call("GET", f"/betaGroups/{gid}/betaTesters", params={"limit": 200})["data"]
    have = {(t["attributes"].get("email") or "").lower() for t in existing}
    users = call("GET", "/users", params={"limit": 200})["data"]
    for u in users:
        a = u["attributes"]
        email = (a.get("username") or "").lower()
        if not email or email in have:
            continue
        call("POST", "/betaTesters", json={"data": {
            "type": "betaTesters",
            "attributes": {"email": email, "firstName": a.get("firstName") or "",
                           "lastName": a.get("lastName") or ""},
            "relationships": {"betaGroups": {"data": [{"type": "betaGroups", "id": gid}]}}}})
        print(f"Added a tester to '{group['attributes'].get('name')}'")
    print(f"TestFlight group '{group['attributes'].get('name')}' is ready")


def prepare() -> None:
    bundle = ensure_bundle_id()
    team_id = os.environ.get("APPLE_TEAM_ID") or bundle["attributes"].get("seedId", "")
    if not team_id:
        sys.exit("::error::Could not work out the Team ID; add an APPLE_TEAM_ID variable")
    output("team_id", team_id)
    print(f"Team ID: {team_id}")

    app = find_app()
    if app is None:
        sys.exit(
            "::error::No app in App Store Connect for " + BUNDLE_ID + " yet. "
            "Create it once: appstoreconnect.apple.com -> Apps -> + -> New App -> iOS, "
            "pick bundle ID " + BUNDLE_ID + ", any name and SKU. Then re-run this build.")
    print(f"App found: {app['attributes']['name']}")

    try:
        ensure_tester_group(app["id"])
    except RuntimeError as e:
        warn("Could not set up the TestFlight tester group automatically; add yourself "
             "under the app's TestFlight tab -> Internal Testing. Details: " + str(e))


# ---------------------------------------------------------------- announce

def announce() -> None:
    build_number = os.environ["BUILD_NUMBER"]
    label = os.environ.get("LABEL", "")
    commit_url = os.environ.get("COMMIT_URL", "")
    app = find_app()
    if app is None:
        sys.exit(f"No App Store Connect app with bundle ID {BUNDLE_ID}")
    app_id = app["id"]

    # Builds show up a few minutes after upload, then process for a while.
    build = None
    deadline = time.time() + 50 * 60
    while time.time() < deadline:
        found = call("GET", "/builds", params={
            "filter[app]": app_id, "filter[version]": build_number,
            "fields[builds]": "processingState,version"})["data"]
        state = found[0]["attributes"]["processingState"] if found else "NOT_YET_VISIBLE"
        print(f"build {build_number}: {state}", flush=True)
        if state == "VALID":
            build = found[0]
            break
        if state in ("FAILED", "INVALID"):
            sys.exit(f"Apple rejected build {build_number}: {state}")
        time.sleep(30)
    if build is None:
        sys.exit("Timed out waiting for Apple to process the build")

    whats_new = f"{label}\n{commit_url}".strip()
    try:
        locs = call("GET", f"/builds/{build['id']}/betaBuildLocalizations")["data"]
        if locs:
            for loc in locs:
                call("PATCH", f"/betaBuildLocalizations/{loc['id']}", json={"data": {
                    "type": "betaBuildLocalizations", "id": loc["id"],
                    "attributes": {"whatsNew": whats_new}}})
        else:
            call("POST", "/betaBuildLocalizations", json={"data": {
                "type": "betaBuildLocalizations",
                "attributes": {"locale": "en-US", "whatsNew": whats_new},
                "relationships": {"build": {"data": {"type": "builds", "id": build["id"]}}}}})
        print("Set What to Test:", whats_new)
    except RuntimeError as e:
        warn(f"Could not set What to Test: {e}")

    # Groups with automatic distribution already get every build; add it to any others.
    for g in call("GET", f"/apps/{app_id}/betaGroups")["data"]:
        a = g["attributes"]
        if a.get("isInternalGroup") and not a.get("hasAccessToAllBuilds"):
            try:
                call("POST", f"/betaGroups/{g['id']}/relationships/builds",
                     json={"data": [{"type": "builds", "id": build["id"]}]})
                print("Added build to group:", a.get("name"))
            except RuntimeError as e:
                warn(f"Could not add build to group {a.get('name')}: {e}")


if __name__ == "__main__":
    {"prepare": prepare, "announce": announce}[sys.argv[1]]()
