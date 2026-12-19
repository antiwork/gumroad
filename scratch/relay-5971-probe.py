import base64, json, os, urllib.request, urllib.error
U = "https://coconut-push.gumroad.workers.dev"
def call(method, path, body=None, headers=None):
    req = urllib.request.Request(U + path, method=method, data=None if body is None else json.dumps(body).encode(),
                                 headers={"content-type": "application/json", "user-agent": "curl/8.7.1", **(headers or {})})
    try:
        r = urllib.request.urlopen(req, timeout=20); code, text = r.status, r.read().decode()
    except urllib.error.HTTPError as e:
        code, text = e.code, e.read().decode()
    try:
        j = json.loads(text); j.pop("challenge", None) and j.update(challenge="<set>"); text = json.dumps(j)
    except Exception: pass
    return code, text
key = lambda: base64.b64encode(os.urandom(32)).decode()
print("health", call("GET", "/health"))
print("ios challenge", call("POST", "/v1/challenge", {"key_id": key(), "environment": "production"}))
k = key()
print("fcm challenge", call("POST", "/v1/challenge", {"key_id": k, "environment": "fcm"}))
data = {"challenge": "x", "device_id": "00000000-0000-4000-8000-000000000000", "token": "a" * 40,
        "encryption_key": key(), "environment": "fcm", "app_id": "com.gumroad.coconut.exact"}
print("fcm register, no proof", call("POST", "/v1/register", {"key_id": k, "payload": base64.b64encode(json.dumps(data).encode()).decode()}))
print("route DELETE, no auth", call("DELETE", "/v1/routes/" + "a" * 64)[0])
print("route send, no auth", call("POST", "/v1/routes/" + "a" * 64 + "/send")[0])
