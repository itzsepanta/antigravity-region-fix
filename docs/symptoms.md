# Symptoms and error codes

## 1. Where the error comes from

```
HTTP 400
{
  "error": {
    "code": 400,
    "message": "User location is not supported for the API use.",
    "status": "FAILED_PRECONDITION"
  }
}
```

This is not a local application error. It is returned by **Google's frontend**.
The response headers identify it:

| Header | Meaning |
|---|---|
| `Server: ESF` | Google frontend gateway |
| `X-Cloudaicompanion-Trace-Id` | Trace ID for Google AI backends (Code Assist / agent-style APIs) |
| `Content-Type: text/event-stream` | Streaming endpoint, which is why the error can look like "the stream broke" |
| `Server-Timing: gfet4t7; dur=…` | Server-side timing, usually around one second |

A `dur` value near 1000 ms means the request **reached Google and received a
business response**. The network path works.

## 2. Do not conflate these errors

| HTTP | status | Meaning | Where to look |
|---|---|---|---|
| 400 | `FAILED_PRECONDITION` + `User location…` | The region of the request IP is not supported | Exit IP / node |
| 400 | `INVALID_ARGUMENT` + `API_KEY_INVALID` | The credential is invalid | Key / account |
| 401 | `UNAUTHENTICATED` | Missing or expired sign-in state | OAuth token / sign-in again |
| 403 | `PERMISSION_DENIED` | Authenticated but not permitted | Project, subscription, region allowlist |
| 429 | `RESOURCE_EXHAUSTED` | Quota or rate limit | Request rate, quota |

**Order matters.** Most Google APIs authenticate first and evaluate location
second. A `401` or `API_KEY_INVALID` response from a keyless probe therefore
**cannot** support the conclusion "the region is accepted". The location check
was never reached.

This differs from the upstream document, which marks an invalid key as a
passed region check. Treat credential failures as an **inconclusive** region
verdict, not a positive one.

## 3. Common non-error symptoms

| Symptom | Explanation |
|---|---|
| The UI spins and then fails | The connection may be reset because the process is not using the proxy. Use `tools\netmon.ps1` to look for direct connections |
| Some features work, chat does not | Classic rule-coverage gap: the main domain is proxied, a prefixed domain is missed |
| Works during the day, fails at night | Automatic node selection moved traffic to an unsupported node |
| Suddenly works or fails after changing networks | The exit IP changed, or a link bypassed the proxy |

## 4. A probe you can run

There is no useful keyless probe for the region decision. Use a real key and a
minimal request:

```powershell
# Same request through the unified CLI
$env:GEMINI_API_KEY = "your-own-key"
.\arf.ps1 region

# Or run the tool script directly
.\tools\check-api-region.ps1
```

The request is `GET https://generativelanguage.googleapis.com/v1beta/models`
with the key in the `x-goog-api-key` header. The response is classified as
follows:

| Result | Direction |
|---|---|
| `HTTP 200` (exit `0`) | This request was not location-rejected. Account or project restrictions can still apply elsewhere |
| `User location is not supported` (exit `1`) | The path works, the region is rejected; fix the exit |
| `API_KEY_INVALID` / `401` (exit `2`) | Credential or authentication problem; the region is still unknown |
| Timeout / connection reset (exit `4`) | The request did not reach the proxy path; start at the process layer |

Quota (`429`), `INVALID_ARGUMENT`, a non-location `FAILED_PRECONDITION`, and
other unrecognized HTTP results exit `3` and are not region verdicts.

For a connectivity-only check that needs no key, run:

```powershell
.\arf.ps1 doctor --skip-rules
# or: .\tools\doctor.ps1
```

It requests `https://www.gstatic.com/generate_204` through the proxy. A `204`
proves the proxy path works; it says nothing about the Google AI region
decision.
