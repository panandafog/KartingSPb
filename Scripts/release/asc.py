"""Small allowlisted Apple API client. It cannot submit or publish a release."""
import base64
import hashlib
import json
import os
import re
import time
import urllib.error
import urllib.parse
import urllib.request

from .metadata import ReleaseError, asc_locale, release_notes

ORIGIN = "https://api.appstoreconnect.apple.com"
EDITABLE = {"PREPARE_FOR_SUBMISSION", "DEVELOPER_REJECTED", "REJECTED", "METADATA_REJECTED", "INVALID_BINARY"}
ACTIVE = {"WAITING_FOR_REVIEW", "IN_REVIEW", "UNRESOLVED_ISSUES", "CANCELING", "COMPLETING"}
# A mutation must match this list. There is deliberately no PATCH reviewSubmissions,
# appStoreVersionSubmissions, release request, phased release or pricing endpoint.
MUTATIONS = {
    "POST": [r"/v1/(appStoreVersions|appStoreVersionLocalizations|appInfoLocalizations|appStoreReviewDetails|appScreenshotSets|appScreenshots)"],
    "PATCH": [r"/v1/(appStoreVersions|appStoreVersionLocalizations|appInfos|appInfoLocalizations|appStoreReviewDetails|appScreenshots)/[\w-]+",
              r"/v1/appScreenshotSets/[\w-]+/relationships/appScreenshots"],
    "DELETE": [r"/v1/appScreenshots/[\w-]+"]
}


def state(resource):
    attrs = resource.get("attributes", {})
    return attrs.get("appVersionState") or attrs.get("state") or attrs.get("appStoreState")


def relationship(resource, name):
    data = resource.get("relationships", {}).get(name, {}).get("data")
    return data.get("id") if isinstance(data, dict) else None


def payload(kind, attrs=None, rels=None, id=None):
    data = {"type": kind}
    if id:
        data["id"] = id
    if attrs is not None:
        data["attributes"] = attrs
    if rels:
        data["relationships"] = {key: {"data": {"type": typ, "id": value}} for key, (typ, value) in rels.items()}
    return {"data": data}



class ApiError(ReleaseError):
    def __init__(self, status, errors, operation):
        self.status = status
        # Avoid echoing raw responses, review contact details or signed URLs.
        codes = [item.get("code", "") for item in errors if isinstance(item, dict)]
        codes = [code for code in codes if isinstance(code, str) and re.fullmatch(r"[A-Z0-9_.-]+", code)]
        super().__init__(f"{operation} HTTP {status} {' '.join(codes[:5])}")


class NoRedirect(urllib.request.HTTPRedirectHandler):
    def redirect_request(self, req, fp, code, msg, headers, newurl):
        return None


class Client:
    def __init__(self, token=None, opener=None, sleep=time.sleep):
        self.token = token or Token()
        self.opener = opener or urllib.request.build_opener(NoRedirect())
        self.sleep = sleep

    def request(self, method, path, data=None, params=None):
        url = path if path.startswith("https://") else ORIGIN + path
        parsed = urllib.parse.urlparse(url)
        if parsed.scheme != "https" or parsed.netloc != "api.appstoreconnect.apple.com" or parsed.fragment:
            raise ReleaseError("Refused API URL outside Apple's API origin.")
        if method != "GET":
            if parsed.query or not any(re.fullmatch(p, parsed.path) for p in MUTATIONS.get(method, [])):
                raise ReleaseError("Refused mutation: submission/publishing endpoints are unavailable.")
            if method == "POST" and parsed.path == "/v1/appStoreVersions":
                attrs = (data or {}).get("data", {}).get("attributes", {})
                if (set(attrs) != {"platform", "versionString", "releaseType"}
                        or attrs["platform"] != "IOS" or attrs["releaseType"] != "MANUAL"):
                    raise ReleaseError("Only manual iOS drafts can be created.")
            elif '"releaseType"' in json.dumps(data):
                raise ReleaseError("Refused release policy change.")
            if any(k in json.dumps(data) for k in ('"submitted"', '"cancel"', '"earliestReleaseDate"')):
                raise ReleaseError("Refused submission or release-setting change.")
        if params:
            url += ("&" if parsed.query else "?") + urllib.parse.urlencode(params)
        for attempt in range(5):
            req = urllib.request.Request(url, data=json.dumps(data).encode() if data is not None else None,
                                         headers={"Authorization": "Bearer " + self.token(), "Content-Type": "application/json"}, method=method)
            try:
                with self.opener.open(req, timeout=60) as response:
                    body = response.read()
                    return json.loads(body) if body else {}
            except urllib.error.HTTPError as error:
                try:
                    errors = json.loads(error.read()).get("errors", [])
                except (ValueError, AttributeError):
                    errors = []
                error.close()
                if (error.code == 429 or error.code >= 500) and method in {"GET", "PATCH", "DELETE"} and attempt < 4:
                    delay = error.headers.get("Retry-After", "") if error.headers else ""
                    self.sleep(min(float(delay) if delay.isdigit() else 2 ** attempt, 60))
                    continue
                raise ApiError(error.code, errors, f"{method} {parsed.path}") from None
            except (OSError, TimeoutError):
                if method in {"GET", "PATCH", "DELETE"} and attempt < 4:
                    self.sleep(2 ** attempt)
                    continue
                raise ReleaseError("Apple API network timeout/failure. Rerun the same stage; ambiguous POSTs are not blindly retried.") from None

    def list(self, path, params=None):
        result = []
        seen = set()
        while path:
            if path in seen:
                raise ReleaseError("Repeated API pagination URL.")
            seen.add(path)
            response = self.request("GET", path, params=params)
            result.extend(response["data"])
            path = response.get("links", {}).get("next")
            params = None
        return result

    def get(self, path):
        return self.request("GET", path)["data"]

    def create(self, kind, attrs=None, rels=None):
        return self.request("POST", "/v1/" + kind, payload(kind, attrs, rels))["data"]

    def update(self, resource, attrs=None, rels=None):
        return self.request("PATCH", f"/v1/{resource['type']}/{resource['id']}", payload(resource["type"], attrs, rels, resource["id"]))["data"]


class Token:
    def __init__(self):
        self.value = None
        self.expires = 0

    def __call__(self):
        if time.time() >= self.expires - 60:
            import jwt

            try:
                key = base64.b64decode(os.environ["ASC_PRIVATE_KEY_P8_BASE64"], validate=True)
                now = int(time.time())
                self.value = jwt.encode({"iss": os.environ["ASC_ISSUER_ID"], "iat": now - 5,
                                         "exp": now + 900, "aud": "appstoreconnect-v1"}, key,
                                        algorithm="ES256", headers={"kid": os.environ["ASC_KEY_ID"], "typ": "JWT"})
            except (KeyError, OSError, ValueError, jwt.PyJWTError):
                raise ReleaseError("Configure ASC_KEY_ID, ASC_ISSUER_ID and the private-key secret in GitHub.") from None
            self.expires = now + 900
        return self.value


class Store:
    def __init__(self, client, identity, config, report, sleep=time.sleep, clock=time.monotonic):
        self.api, self.identity, self.config, self.report = client, identity, config, report
        self.sleep, self.clock = sleep, clock
        apps = client.list("/v1/apps", {"filter[bundleId]": identity["bundleId"], "limit": 200})
        if len(apps) != 1 or apps[0]["attributes"]["bundleId"] != identity["bundleId"]:
            raise ReleaseError("Create the app record for this Bundle ID in App Store Connect, or grant the API key app access.")
        self.app = apps[0]
        report["appId"] = self.app["id"]

    def versions(self):
        versions = [v for v in self.api.list(f"/v1/apps/{self.app['id']}/appStoreVersions", {"filter[platform]": self.identity["platform"], "limit": 200})
                    if v["attributes"].get("platform") == self.identity["platform"]]
        self.report["availableVersions"] = [f"{v['attributes']['versionString']} ({state(v)})" for v in versions]
        return versions

    def submissions(self):
        return [s for s in self.api.list(f"/v1/apps/{self.app['id']}/reviewSubmissions", {"filter[platform]": self.identity["platform"], "limit": 200})
                if s["attributes"].get("platform") in (None, self.identity["platform"])]

    def _inventory(self):
        submissions = self.submissions()
        if any(state(s) in ACTIVE for s in submissions):
            raise ReleaseError("An active review exists. Resolve it in App Store Connect first.")
        versions = self.versions()
        target = self.identity["version"]
        matches = [v for v in versions if v["attributes"]["versionString"] == target]
        if len(matches) > 1 or (matches and state(matches[0]) not in EDITABLE):
            raise ReleaseError(f"iOS {target} is not uniquely editable. Check the version and review state.")
        return (matches[0] if matches else None), versions, submissions

    def guard(self):
        version, _, _ = self._inventory()
        if not version:
            raise ReleaseError(f"Editable iOS {self.identity['version']} draft missing. Run status again.")
        return version

    def _check_placeholder(self, version):
        path = "/v1/appStoreVersions/" + version["id"]
        if self.api.request("GET", path + "/relationships/build").get("data", "unknown") is not None:
            raise ReleaseError("Initial draft already has a build or the link is unknown.")
        fields = ("description", "keywords", "marketingUrl", "promotionalText", "supportUrl", "whatsNew")
        for locale in self.api.list(path + "/appStoreVersionLocalizations", {"limit": 200}):
            if any(locale["attributes"].get(field) for field in fields):
                raise ReleaseError("Initial draft contains listing text. Its version was preserved.")
            for media in ("appScreenshotSets", "appPreviewSets"):
                if self.api.list(f"/v1/appStoreVersionLocalizations/{locale['id']}/{media}", {"limit": 200}):
                    raise ReleaseError("Initial draft contains media. Its version was preserved.")
        review = self._review_detail(version)
        fields = ("contactFirstName", "contactLastName", "contactPhone", "contactEmail",
                  "notes", "demoAccountName", "demoAccountPassword")
        if review is not None and any(review["attributes"].get(k) for k in fields):
            raise ReleaseError("Initial draft contains review details. Its version was preserved.")
        builds = self.api.list("/v1/builds", {
            "filter[app]": self.app["id"], "filter[preReleaseVersion.platform]": "IOS",
            "filter[preReleaseVersion.version]": self.identity["version"], "limit": 200,
        })
        if not any(b["attributes"].get("processingState") == "VALID"
                   and not b["attributes"].get("expired")
                   and b["attributes"].get("buildAudienceType") != "INTERNAL_ONLY" for b in builds):
            raise ReleaseError(f"Upload a valid App Store build for {self.identity['version']} before renumbering.")

    def draft_plan(self):
        target = self.identity["version"]
        match, versions, submissions = self._inventory()
        if match:
            return "existing", match["id"]
        if len(versions) == 1 and not submissions:
            first = versions[0]
            if (state(first) == "PREPARE_FOR_SUBMISSION"
                    and first["attributes"]["versionString"] in {"1.0", "1.0.0"}):
                self._check_placeholder(first)
                return "renumber", first["id"]
        published = {"READY_FOR_DISTRIBUTION", "READY_FOR_SALE", "REPLACED_WITH_NEW_VERSION",
                     "DEVELOPER_REMOVED_FROM_SALE", "REMOVED_FROM_SALE"}
        def number(value):
            parts = tuple(map(int, value.split(".")))
            return parts + (0,) * (3 - len(parts))
        if any(state(v) not in published or number(v["attributes"]["versionString"]) >= number(target)
               for v in versions):
            raise ReleaseError(f"Cannot create iOS {target}. Existing versions preserved. "
                               + ", ".join(self.report["availableVersions"]))
        return "create", None

    def prepare_version(self, *, dry_run):
        try:
            action, identifier = self.draft_plan()
        finally:
            if "availableVersions" in self.report:
                print("Current iOS versions:", ", ".join(self.report["availableVersions"]) or "none", flush=True)
        target = self.identity["version"]
        print(f"Draft plan for {target}: {action}")
        if dry_run:
            return None
        if action == "existing":
            return self.guard()
        if action == "renumber":
            # Recheck the entire draft, including media, immediately before PATCH.
            if self.draft_plan() != (action, identifier):
                raise ReleaseError("Initial draft changed. Run status again.")
            self.api.update({"type": "appStoreVersions", "id": identifier}, {"versionString": target})
        else:
            try:
                created = self.api.create("appStoreVersions", {
                    "platform": "IOS", "versionString": target, "releaseType": "MANUAL",
                }, {"app": ("apps", self.app["id"])})
                identifier = created["id"]
            except ApiError as error:
                if error.status != 409:
                    raise
                # A concurrent run may have created exactly this draft.
                match, _, _ = self._inventory()
                if not match:
                    raise
                return match
        actual = self.guard()
        if actual["id"] != identifier:
            raise ReleaseError("Unexpected draft returned by Apple. Run status again.")
        return actual

    def editable_info(self):
        infos = self.api.list(f"/v1/apps/{self.app['id']}/appInfos", {"limit": 200})
        matches = [i for i in infos if state(i) in EDITABLE]
        if len(matches) == 1:
            return matches[0], True
        if matches:
            raise ReleaseError("Multiple editable App Information records. Resolve them in ASC.")
        # Reuse shared read-only information only if it matches the listing.
        for states in ({"READY_FOR_REVIEW", "WAITING_FOR_REVIEW", "IN_REVIEW"}, {"READY_FOR_DISTRIBUTION", "READY_FOR_SALE"}):
            matches = [i for i in infos if state(i) in states]
            if len(matches) == 1:
                return matches[0], False
            if matches:
                break
        raise ReleaseError("No unique App Information record. Prepare it in ASC; live/shared review information is never modified.")

    def verify_info(self, info, localizations):
        locales = self.api.list(f"/v1/appInfos/{info['id']}/appInfoLocalizations", {"limit": 200})
        by_locale = {l["attributes"]["locale"]: l for l in locales}
        for locale, expected in localizations.items():
            current = by_locale.get(asc_locale(locale))
            if not current or any(current["attributes"].get(k) != expected[k] for k in ("name", "subtitle", "privacyPolicyUrl")):
                raise ReleaseError("Shared App Information differs from the repository. Edit it in a permitted draft state; reviewed/live information was preserved.")
        for key, expected in self.config.get("appInfoCategories", {}).items():
            actual = relationship(info, key)
            if actual is None:
                actual = self.api.get(f"/v1/appInfos/{info['id']}/{key}")["id"]
            if actual != expected:
                raise ReleaseError("Shared App Information category differs; no live/reviewed fields were changed.")

    def upsert_locale(self, parent, relationship_name, kind, locale, attrs):
        locale = asc_locale(locale)
        existing = self.api.list(f"/v1/{parent['type']}/{parent['id']}/{relationship_name}", {"limit": 200})
        matches = [x for x in existing if x["attributes"]["locale"] == locale]
        if len(matches) > 1:
            raise ReleaseError("Ambiguous localization.")
        # Missing optional values preserve server data; never send empty strings.
        attrs = {k: v for k, v in attrs.items() if v is not None and v != ""}
        if matches:
            changed = {k: v for k, v in attrs.items() if matches[0]["attributes"].get(k) != v}
            return self.api.update(matches[0], changed) if changed else matches[0]
        parent_name = "appInfo" if kind == "appInfoLocalizations" else "appStoreVersion"
        return self.api.create(kind, {"locale": locale, **attrs}, {parent_name: (parent["type"], parent["id"])})

    def metadata(self, version, localizations, copyright):
        if self.guard()["id"] != version["id"]:
            raise ReleaseError("Draft changed during upload.")
        info, writable = self.editable_info()
        if not writable:
            self.verify_info(info, localizations)
        categories = self.config.get("appInfoCategories", {})
        for category in categories.values():
            actual = self.api.get("/v1/appCategories/" + category)
            if actual["id"] != category:
                raise ReleaseError("Unexpected App Store category identity.")
        if categories and writable:
            self.api.update(info, rels={key: ("appCategories", value) for key, value in categories.items()})
        self.api.update(version, {"copyright": copyright})
        result = {}
        update = any(state(v) in {"READY_FOR_DISTRIBUTION", "READY_FOR_SALE", "REPLACED_WITH_NEW_VERSION"} for v in self.versions())
        for locale, attrs in localizations.items():
            if writable:
                self.upsert_locale(info, "appInfoLocalizations", "appInfoLocalizations", locale,
                                   {k: attrs[k] for k in ("name", "subtitle", "privacyPolicyUrl") if k in attrs})
            values = {k: v for k, v in attrs.items() if k not in {"name", "subtitle", "privacyPolicyUrl"}}
            notes = release_notes(self.identity["version"], locale)
            if update and notes:
                values["whatsNew"] = notes
            result[locale] = self.upsert_locale(version, "appStoreVersionLocalizations", "appStoreVersionLocalizations", locale, values)
            if update and not result[locale]["attributes"].get("whatsNew"):
                raise ReleaseError(f"Provide AppStore/release-notes/{self.identity['version']}/{locale}.txt for this update.")
        self.report["metadata"] = "SUCCEEDED"
        return result

    def _review_detail(self, version):
        # An unset to-one relationship may return HTTP 200 with data: null or HTTP 404.
        try:
            return self.api.get(f"/v1/appStoreVersions/{version['id']}/appStoreReviewDetail")
        except ApiError as error:
            if error.status != 404:
                raise
            return None

    def configure_review(self, version, attrs):
        if self.guard()["id"] != version["id"]:
            raise ReleaseError("Draft changed during upload.")
        phone = os.environ.get("ASC_REVIEW_CONTACT_PHONE", "").strip()
        if phone:
            attrs = {**attrs, "contactPhone": phone}
        existing = self._review_detail(version)
        merged = (existing or {}).get("attributes", {}) | attrs
        missing = [key for key in ("contactFirstName", "contactLastName", "contactEmail", "contactPhone", "notes") if not merged.get(key)]
        if missing:
            raise ReleaseError("Missing App Review fields: " + ", ".join(missing) + ". Set ASC_REVIEW_CONTACT_PHONE in GitHub Secrets; other values come from metadata.")
        if merged.get("demoAccountRequired"):
            for key in ("demoAccountName", "demoAccountPassword"):
                if not merged.get(key):
                    raise ReleaseError("Demo account required but credentials missing; do not invent an account.")
        if existing:
            changed = {key: value for key, value in attrs.items() if existing["attributes"].get(key) != value}
            if changed:
                self.api.update(existing, changed)
        else:
            self.api.create("appStoreReviewDetails", attrs, {"appStoreVersion": ("appStoreVersions", version["id"])})
        self.report["review"] = "SUCCEEDED"

def upload_asset_operations(operations, data, opener=None, sleep=time.sleep):
    opener = opener or urllib.request.build_opener(NoRedirect())
    for operation in operations:
        if urllib.parse.urlparse(operation["url"]).scheme != "https" or operation["method"] != "PUT":
            raise ReleaseError("Unexpected Apple asset upload operation.")
        offset, length = operation["offset"], operation["length"]
        if offset < 0 or length <= 0 or offset + length > len(data):
            raise ReleaseError("Invalid asset upload byte range.")
        headers = {h["name"]: h["value"] for h in operation.get("requestHeaders", [])}
        if any(h.lower() == "authorization" for h in headers):
            raise ReleaseError("Unexpected authorization on a presigned asset upload.")
        for attempt in range(4):
            try:
                # Separate opener: never attach the ASC Bearer token to storage URLs.
                with opener.open(urllib.request.Request(operation["url"], data[offset:offset + length], headers, method="PUT"), timeout=90):
                    break
            except (OSError, TimeoutError):
                if attempt == 3:
                    raise ReleaseError("Apple asset transfer failed; rerun metadata. Signed storage URLs are intentionally not logged.") from None
                sleep(2 ** attempt)


def checksum_of(asset):
    return (asset["attributes"].get("sourceFileChecksum") or "").lower()


def filename(file, data):
    return f"karting-{file.parent.name}-{file.stem}-{hashlib.sha256(data).hexdigest()[:16]}.png"


def managed_screenshot(asset):
    # Friendly app-prefixed filenames may belong to the owner. Only our complete
    # theme/scene/content-hash convention is an automation ownership marker.
    return bool(re.fullmatch(r"karting-(light|dark)-[0-9]{2}-[a-z0-9-]+-[0-9a-f]{16}\.png",
                             asset.get("attributes", {}).get("fileName") or ""))


def screenshots(store, localization, group, files):
    api = store.api
    store.guard()
    sets = api.list(f"/v1/appStoreVersionLocalizations/{localization['id']}/appScreenshotSets", {"limit": 200})
    matches = [s for s in sets if s["attributes"]["screenshotDisplayType"] == group["displayType"]]
    if len(matches) > 1:
        raise ReleaseError("Ambiguous screenshot set.")
    aset = matches[0] if matches else api.create("appScreenshotSets", {"screenshotDisplayType": group["displayType"]},
                                                {"appStoreVersionLocalization": ("appStoreVersionLocalizations", localization["id"])})
    existing = api.list(f"/v1/appScreenshotSets/{aset['id']}/appScreenshots", {"limit": 200})
    expected_checksums = {hashlib.md5(f.read_bytes()).hexdigest() for f in files}
    foreign = [a for a in existing if not managed_screenshot(a)
               and checksum_of(a) not in expected_checksums]
    if foreign:
        raise ReleaseError("Screenshot set contains unrelated unmanaged images. Existing images were preserved; review this set in ASC.")
    # Adopt identical manually uploaded PNGs without deleting or renaming them.
    wanted_names = {filename(f, f.read_bytes()) for f in files}
    # Apple permits at most ten reservations per set. Prune only our obsolete
    # managed assets before replacements when otherwise capacity would be exceeded.
    missing = sum(not any(checksum_of(a) == hashlib.md5(f.read_bytes()).hexdigest()
                          or a["attributes"].get("fileName") == filename(f, f.read_bytes())
                          for a in existing) for f in files)
    if len(existing) + missing > 10:
        obsolete = [a for a in existing if managed_screenshot(a)
                    and a["attributes"].get("fileName") not in wanted_names
                    and checksum_of(a) not in expected_checksums]
        for old in obsolete:
            api.request("DELETE", "/v1/appScreenshots/" + old["id"])
            existing.remove(old)
        if len(existing) + missing > 10:
            raise ReleaseError("Unmanaged/duplicate screenshots occupy the ten-image limit; review them in ASC. They were not deleted.")
    desired = []
    discarded = set()
    for index, file in enumerate(files, 1):
        locale = localization["attributes"]["locale"]
        progress = f"Screenshots {locale} / {group['folder']} {index}/{len(files)} {file.parent.name}/{file.name}"
        print(progress + " — checking", flush=True)
        data = file.read_bytes()
        checksum = hashlib.md5(data).hexdigest()
        name = filename(file, data)
        matches = [a for a in existing if a["attributes"].get("fileName") == name]
        if not matches:
            matches = [a for a in existing if checksum_of(a) == checksum
                       and a["attributes"].get("assetDeliveryState", {}).get("state") == "COMPLETE"]
        if len(matches) > 1:
            raise ReleaseError("Duplicate managed screenshot reservations. Remove the duplicates in ASC first.")
        asset = matches[0] if matches else None
        if asset and asset["attributes"].get("assetDeliveryState", {}).get("state") == "FAILED":
            api.request("DELETE", "/v1/appScreenshots/" + asset["id"])
            discarded.add(asset["id"])
            asset = None
        if not asset:
            asset = api.create("appScreenshots", {"fileName": name, "fileSize": len(data)}, {"appScreenshotSet": ("appScreenshotSets", aset["id"])})
        delivery = asset["attributes"].get("assetDeliveryState", {}).get("state")
        if delivery == "COMPLETE" and checksum_of(asset) != checksum:
            raise ReleaseError("Completed screenshot checksum does not match local source.")
        if delivery not in {"COMPLETE", "UPLOAD_COMPLETE"}:
            print(progress + " — uploading", flush=True)
            operations = asset["attributes"].get("uploadOperations")
            if not operations:
                raise ReleaseError("Screenshot reservation has no upload operations. Retry metadata or inspect the reservation in ASC.")
            upload_asset_operations(operations, data)
            api.update(asset, {"uploaded": True, "sourceFileChecksum": checksum})
        print(progress + " — " + ("reusing COMPLETE" if delivery == "COMPLETE" else "processing"), flush=True)
        deadline = store.clock() + store.config["assetTimeoutSeconds"]
        while True:
            fresh = api.get("/v1/appScreenshots/" + asset["id"])
            delivery = fresh["attributes"].get("assetDeliveryState", {})
            if delivery.get("state") == "COMPLETE":
                if checksum_of(fresh) != checksum:
                    raise ReleaseError("Screenshot checksum changed during processing.")
                break
            if delivery.get("state") == "FAILED":
                raise ReleaseError("Apple screenshot processing failed. Rerun metadata to recreate only the failed managed reservation.")
            if store.clock() >= deadline:
                raise ReleaseError("Apple screenshot processing is unfinished. Rerun metadata; uploaded assets will be reused.")
            store.sleep(5)
        desired.append(asset["id"])
        print(progress + " — COMPLETE", flush=True)
    # Delete obsolete managed images only after all replacements are complete.
    store.guard()
    for old in existing:
        if (old["id"] not in desired and old["id"] not in discarded
                and managed_screenshot(old)):
            api.request("DELETE", "/v1/appScreenshots/" + old["id"])
    api.request("PATCH", f"/v1/appScreenshotSets/{aset['id']}/relationships/appScreenshots",
                {"data": [{"type": "appScreenshots", "id": id} for id in desired]})
