#!/usr/bin/env python3
"""Local JSON-RPC fixture for the native Wave chat review test."""

import json
import re
import sys


def receive():
    return json.loads(input())


def emit(**message):
    print(json.dumps(message), flush=True)


def tool(request_id, thread, turn, name, arguments):
    emit(id=request_id, method="item/tool/call", params={
        "threadId": thread, "turnId": turn, "callId": str(request_id),
        "tool": name, "arguments": arguments,
    })
    response = receive()
    assert response["id"] == request_id and response["result"]["success"], response
    return json.loads(response["result"]["contentItems"][0]["text"])


def main():
    if sys.argv[1:] == ["--version"]:
        print("codex-cli 1.0.0")
        return
    profile = next(re.search(r"wave_read_[a-f0-9]+", arg)[0]
                   for arg in sys.argv if arg.startswith("permissions="))
    features = {arg[9:].split("=")[0]: False for arg in sys.argv
                if arg.startswith("features.") and arg.endswith("=false")}
    features["skip_host_skill_discovery"] = True
    thread, model = "wave-fixture-thread", "wave-local-fixture"
    while True:
        try:
            request = receive()
        except EOFError:
            return
        method, params = request["method"], request.get("params", {})
        if method == "initialized":
            continue
        if method in ("initialize", "account/read"):
            result = {}
        elif method == "config/read":
            result = {"config": {
                "approval_policy": "never", "sandbox_mode": "read-only", "web_search": "disabled",
                "project_doc_max_bytes": 0, "plugins": {"_default": {"enabled": False}},
                "features": features,
                "permissions": {profile: {"network": {"enabled": False}, "filesystem": {":minimal": "read"}}},
            }}
        elif method == "model/list":
            result = {"data": [{"id": model, "model": model, "displayName": "Local test fixture",
                                "isDefault": True, "defaultReasoningEffort": "low",
                                "supportedReasoningEfforts": [{"reasoningEffort": "low"}]}]}
        elif method == "thread/start":
            result = {"isolatedDynamicTools": True, "model": params["model"], "approvalPolicy": "never",
                      "thread": {"id": thread, "ephemeral": True}, "cwd": params["cwd"],
                      "sandbox": {"type": "readOnly", "networkAccess": False},
                      "activePermissionProfile": {"id": profile}, "instructionSources": []}
        elif method == "turn/start":
            turn = "wave-fixture-turn"
            prompt = params["input"][0]["text"]
            emit(id=request["id"], result={"turn": {"id": turn}})
            context = tool(100, thread, turn, "wave_inspect_draft", {})
            tracks = {track["name"]: track for track in context["state"]["tracks"]}
            if "Use External Air" in prompt or "Replace Room Bed" in prompt:
                selection = context["selection"]
                start, end = selection["startMs"], selection["endMs"]
                assert context["scope"] == "selection" and end > start
                if "Use External Air" in prompt:
                    material = next(asset for asset in context["state"]["projectMaterials"]
                                    if asset["name"].lower().removesuffix(".wav") == "external air")
                    plan = [{"operation": "replace_sound", "material_id": material["id"]}]
                else:
                    plan = [
                        {"operation": "generate_sound",
                         "prompt": "A quiet dry room with a distant steady air vent, without speech or music.",
                         "duration_seconds": (end - start + 999) // 1000, "ambience": True},
                        {"operation": "replace_sound"},
                    ]
                tool(101, thread, turn, "wave_stage_timeline_edit",
                     {"start_ms": start, "end_ms": end, "operations": plan})
                operations = []
                reply = "An in-place room tone replacement is ready for mix comparison."
            elif "Duck Background" in prompt:
                operations = [
                    {"operation": "track_volume_point", "track_id": tracks["Background"]["id"],
                     "start_ms": at, "value": gain}
                    for at, gain in ((1000, 0), (1500, -900), (4000, -900), (4500, 0))
                ]
                reply = "Four volume points are ready for audition."
            else:
                assert "Dialogue A" in prompt
                operations = [
                    {"operation": "clip_gain", "clip_id": tracks[name]["clips"][0]["id"], "value": gain}
                    for name, gain in zip(("Dialogue A", "Dialogue B", "Dialogue C"), (-600, 300, -900))
                ]
                reply = "Three dialogue clips are ready for audition."
            for index, operation in enumerate(operations, start=101):
                tool(index, thread, turn, "wave_stage_edit", operation)
            emit(method="item/completed", params={"threadId": thread, "turnId": turn,
                 "item": {"type": "agentMessage", "text": reply}})
            emit(method="turn/completed", params={"threadId": thread, "turn": {"id": turn, "status": "completed"}})
            continue
        else:
            raise RuntimeError(f"Unexpected test request {method}")
        emit(id=request["id"], result=result)


if __name__ == "__main__":
    main()
