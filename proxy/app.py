import os
from typing import Dict, Iterable

import httpx
from fastapi import FastAPI, HTTPException, Request, Response


NIFI_HOST = os.getenv("NIFI_BASE_URL", "http://127.0.0.1:8080").rstrip("/")
PROXY_AUTH_TOKEN = os.getenv("PROXY_AUTH_TOKEN", "")
FORWARDED_HEADER_PREFIXES: Iterable[str] = ("content-", "accept", "authorization", "cookie")

app = FastAPI(title="NiFi Proxy", version="1.0.0")


def _clean_headers(headers: Dict[str, str]) -> Dict[str, str]:
    """
    Remove hop-by-hop headers that should not be forwarded and keep
    a safe subset NiFi might require.
    """
    filtered: Dict[str, str] = {}
    for key, value in headers.items():
        lk = key.lower()
        if lk in {"host", "content-length", "connection"}:
            continue
        # Remove X-Forwarded-Port to prevent NiFi from generating :80 URLs
        if lk.startswith("x-forwarded-"):
            continue
        if any(lk.startswith(prefix) for prefix in FORWARDED_HEADER_PREFIXES):
            filtered[key] = value
        elif lk.startswith("x-nifi-"):
            filtered[key] = value
    return filtered


@app.get("/health", summary="Liveness probe")
async def health() -> Dict[str, str]:
    return {"status": "ok"}


@app.api_route("/{path:path}", methods=["GET", "POST", "PUT", "PATCH", "DELETE", "OPTIONS", "HEAD"])
async def proxy_request(path: str, request: Request) -> Response:
    """
    Forward any request to NiFi (both UI and API) and return its response.
    The proxy strips X-Forwarded-Port to prevent NiFi from generating :80 URLs.
    """
    if PROXY_AUTH_TOKEN:
        token = request.headers.get("x-proxy-auth", "")
        if token != PROXY_AUTH_TOKEN:
            raise HTTPException(status_code=401, detail="Invalid proxy auth token")

    # Forward to NiFi - if path is empty, default to /nifi (UI root)
    target_path = path if path else "nifi"
    target_url = f"{NIFI_HOST}/{target_path}"
    if request.url.query:
        target_url = f"{target_url}?{request.url.query}"

    headers = _clean_headers(dict(request.headers))
    body = await request.body()

    try:
        async with httpx.AsyncClient(timeout=60.0, follow_redirects=True) as client:
            resp = await client.request(
                method=request.method,
                url=target_url,
                content=body if body else None,
                headers=headers,
            )
    except httpx.RequestError as exc:
        raise HTTPException(status_code=502, detail=f"Error contacting NiFi: {exc}") from exc

    # Strip problematic headers from NiFi's response
    response_headers = {
        key: value
        for key, value in resp.headers.items()
        if key.lower() not in {
            "content-length", 
            "transfer-encoding", 
            "content-encoding", 
            "connection",
            "content-security-policy",  # Let Snowflake handle CSP
        }
    }
    return Response(content=resp.content, status_code=resp.status_code, headers=response_headers)

