#!/usr/bin/env python3
"""
Apply a predefined NiFi flow specification to the running NiFi instance.
The specification is expressed as a simplified JSON structure (see nifi-flow.json).
This script waits for NiFi's REST API to become ready, creates/updates a parameter
context using container environment variables, and materializes the processors
and connections defined in the specification if the root process group is empty.
"""

from __future__ import annotations

import json
import os
import sys
import time
from typing import Any, Dict, List

import requests


def env_var(name: str, default: str | None = None, required: bool = False) -> str:
    value = os.environ.get(name, default)
    if required and not value:
        raise RuntimeError(f"Missing required environment variable: {name}")
    return value or ""


class NiFiFlowApplier:
    def __init__(self, flow_path: str) -> None:
        port = os.environ.get("NIFI_WEB_HTTP_PORT", "8080")
        self.base_url = os.environ.get(
            "NIFI_API_BASE_URL", f"http://localhost:{port}/nifi-api"
        ).rstrip("/")
        self.session = requests.Session()
        self.session.headers.update({"Content-Type": "application/json"})
        self.flow_path = flow_path
        self.param_context_name = os.environ.get(
            "NIFI_FLOW_PARAM_CONTEXT", "CDC Parameters"
        )
        self.param_defs = [
            ("postgres.host", env_var("POSTGRES_HOST", required=True), False),
            ("postgres.port", env_var("POSTGRES_PORT", "5432"), False),
            ("postgres.user", env_var("POSTGRES_USER", required=True), False),
            ("postgres.password", env_var("POSTGRES_PASSWORD", ""), True),
            ("postgres.database", env_var("POSTGRES_DATABASE", required=True), False),
            ("snowflake.account", env_var("SNOWFLAKE_ACCOUNT", ""), False),
            ("snowflake.host", env_var("SNOWFLAKE_HOST", ""), False),
            ("snowflake.database", env_var("SNOWFLAKE_DATABASE", ""), False),
            ("snowflake.schema", env_var("SNOWFLAKE_SCHEMA", ""), False),
            ("snowflake.warehouse", env_var("SNOWFLAKE_WAREHOUSE", ""), False),
            ("snowflake.role", env_var("SNOWFLAKE_ROLE", ""), False),
            ("snowflake.stage", env_var("SNOWFLAKE_STAGE", "CDC_STAGE"), False),
            ("snowflake.token_path", env_var("SNOWFLAKE_TOKEN_PATH", ""), False),
            ("snowflake.user", env_var("SNOWFLAKE_USER", ""), False),
            ("snowflake.password", env_var("SNOWFLAKE_PASSWORD", ""), True),
            ("cdc.table", env_var("CDC_TABLE", "PUBLIC.USERS"), False),
            ("cdc.max.columns", env_var("CDC_MAX_COLUMNS", "id"), False),
        ]

    def wait_for_api(self, timeout_seconds: int = 180) -> None:
        deadline = time.time() + timeout_seconds
        last_error = None
        diagnostics_url = f"{self.base_url}/system-diagnostics"
        while time.time() < deadline:
            try:
                resp = self.session.get(diagnostics_url, timeout=5)
                if resp.ok:
                    return
                last_error = f"HTTP {resp.status_code}"
            except Exception as exc:  # noqa: BLE001
                last_error = str(exc)
            time.sleep(3)
        raise RuntimeError(f"NiFi API not reachable: {last_error}")

    def is_root_empty(self) -> bool:
        flow_url = f"{self.base_url}/flow/process-groups/root"
        resp = self.request("GET", flow_url)
        data = resp.json()
        processors = data.get("processGroupFlow", {}).get("flow", {}).get("processors", [])
        connections = data.get("processGroupFlow", {}).get("flow", {}).get("connections", [])
        return not processors and not connections

    def ensure_parameter_context(self) -> str:
        contexts = self.request(
            "GET", f"{self.base_url}/flow/parameter-contexts"
        )
        items = contexts.json().get("parameterContexts", [])
        for ctx in items:
            component = ctx.get("component", {})
            if component.get("name") == self.param_context_name:
                return ctx["component"]["id"]

        payload = {
            "revision": {"version": 0},
            "component": {
                "name": self.param_context_name,
                "description": "Auto-generated CDC parameters",
                "parameters": [
                    {
                        "parameter": {
                            "name": name,
                            "value": value,
                            "sensitive": sensitive,
                        }
                    }
                    for name, value, sensitive in self.param_defs
                ],
            },
        }
        resp = self.request(
            "POST", f"{self.base_url}/parameter-contexts", json=payload
        )
        return resp.json()["component"]["id"]

    def assign_parameter_context(self, context_id: str) -> None:
        pg = self.request("GET", f"{self.base_url}/process-groups/root")
        entity = pg.json()
        revision = entity["revision"]
        payload = {
            "revision": {"version": revision["version"]},
            "component": {
                "id": "root",
                "parameterContext": {"id": context_id},
            },
        }
        self.request("PUT", f"{self.base_url}/process-groups/root", json=payload)

    def load_flow_spec(self) -> Dict[str, Any]:
        with open(self.flow_path, "r", encoding="utf-8") as handle:
            return json.load(handle)

    def create_controller_services(
        self, flow_contents: Dict[str, Any], pg_id: str
    ) -> Dict[str, str]:
        service_ids: Dict[str, str] = {}
        url = f"{self.base_url}/process-groups/{pg_id}/controller-services"
        for svc in flow_contents.get("controllerServices", []):
            payload = {
                "revision": {"version": 0},
                "component": {
                    "name": svc["name"],
                    "type": svc["type"],
                    "bundle": svc["bundle"],
                    "properties": svc.get("properties", {}),
                },
            }
            entity = self.request("POST", url, json=payload).json()
            svc_id = entity["component"]["id"]
            service_ids[svc["identifier"]] = svc_id
            self.enable_controller_service(entity)
        return service_ids

    def enable_controller_service(self, entity: Dict[str, Any]) -> None:
        svc_id = entity["component"]["id"]
        revision = entity["revision"]["version"]
        payload = {
            "revision": {"version": revision},
            "component": {"id": svc_id, "state": "ENABLED"},
        }
        self.request(f"PUT", f"{self.base_url}/controller-services/{svc_id}", json=payload)

    def create_processors(
        self,
        flow_contents: Dict[str, Any],
        pg_id: str,
        controller_services: Dict[str, str],
    ) -> Dict[str, str]:
        processor_ids: Dict[str, str] = {}
        url = f"{self.base_url}/process-groups/{pg_id}/processors"
        for proc in flow_contents.get("processors", []):
            properties = {
                key: self.resolve_property(value, controller_services)
                for key, value in proc["config"].get("properties", {}).items()
            }
            payload = {
                "revision": {"version": 0},
                "component": {
                    "name": proc["name"],
                    "type": proc["type"],
                    "bundle": proc["bundle"],
                    "position": proc["position"],
                    "config": {
                        "properties": properties,
                        "autoTerminatedRelationships": proc["config"].get(
                            "autoTerminatedRelationships", []
                        ),
                    },
                },
            }
            resp = self.request("POST", url, json=payload)
            processor_ids[proc["identifier"]] = resp.json()["component"]["id"]
        return processor_ids

    def create_connections(
        self,
        flow_contents: Dict[str, Any],
        pg_id: str,
        id_map: Dict[str, str],
    ) -> None:
        url = f"{self.base_url}/process-groups/{pg_id}/connections"
        for conn in flow_contents.get("connections", []):
            source_id = id_map[conn["source"]["id"]]
            destination_id = id_map[conn["destination"]["id"]]
            payload = {
                "revision": {"version": 0},
                "component": {
                    "name": conn["name"],
                    "parentGroupId": pg_id,
                    "source": {"id": source_id, "type": "PROCESSOR"},
                    "destination": {"id": destination_id, "type": "PROCESSOR"},
                    "selectedRelationships": conn.get("selectedRelationships", []),
                    "backPressureObjectThreshold": 10000,
                    "backPressureDataSizeThreshold": "1 GB",
                    "flowFileExpiration": "0 sec",
                    "prioritizers": [],
                },
            }
            self.request("POST", url, json=payload)

    def apply(self) -> None:
        self.wait_for_api()
        if not self.is_root_empty():
            print("bootstrap-flow: root process group already populated, skipping")
            return

        context_id = self.ensure_parameter_context()
        self.assign_parameter_context(context_id)

        data = self.load_flow_spec()
        flow_contents = data.get("flowContents", {})
        root_pg = self.request("GET", f"{self.base_url}/process-groups/root")
        pg_id = root_pg.json()["component"]["id"]

        controller_services = self.create_controller_services(flow_contents, pg_id)
        proc_ids = self.create_processors(flow_contents, pg_id, controller_services)
        self.create_connections(flow_contents, pg_id, proc_ids)
        print("bootstrap-flow: flow applied successfully")

    def request(self, method: str, url: str, **kwargs: Any) -> requests.Response:
        resp = self.session.request(method, url, timeout=10, **kwargs)
        try:
            resp.raise_for_status()
        except requests.HTTPError as exc:  # noqa: BLE001
            body = exc.response.text if exc.response is not None else "No response body"
            raise RuntimeError(f"{method} {url} failed: {body}") from exc
        return resp

    @staticmethod
    def resolve_property(value: Any, service_ids: Dict[str, str]) -> Any:
        if isinstance(value, str) and value.startswith("{{controllerService:") and value.endswith("}}"):
            name = value[len("{{controllerService:") : -2]
            return service_ids.get(name, "")
        return value


def main() -> None:
    if len(sys.argv) > 1:
        flow_path = sys.argv[1]
    else:
        flow_path = os.environ.get("NIFI_FLOW_SPEC", "/opt/nifi/assets/nifi-flow.json")

    if not os.path.isfile(flow_path):
        print(f"bootstrap-flow: flow spec {flow_path} not found, skipping")
        return

    applier = NiFiFlowApplier(flow_path)
    try:
        applier.apply()
    except Exception as exc:  # noqa: BLE001
        print(f"bootstrap-flow: failed to apply flow: {exc}")


if __name__ == "__main__":
    main()

