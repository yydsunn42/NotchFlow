#!/bin/bash
# Universal reporter script for NotchFlow Agent Monitor (http://127.0.0.1:47891)
# Supports:
#   1) Antigravity hooks: ./notchflow-report.sh --antigravity <PreInvocation|PreToolUse|PostInvocation|Stop|SessionStart>
#   2) Codex CLI notify:  ./notchflow-report.sh --codex '<json_payload>'
#   3) Generic CLI:       ./notchflow-report.sh --agent myagent --status running --title "Task" --detail "Step 1"

set -u

ENDPOINT="http://127.0.0.1:47891/api/agent/status"

post_status() {
  local payload="$1"
  curl -sS -m 1 -X POST "$ENDPOINT" \
    -H "Content-Type: application/json" \
    -d "$payload" >/dev/null 2>&1 || true
}

if [[ "${1:-}" == "--antigravity" ]]; then
  EVENT="${2:-PreInvocation}"
  INPUT="$(cat || true)"

  PAYLOAD=$(/usr/bin/python3 - "$EVENT" "$INPUT" << 'PY'
import json, re, sys

event = sys.argv[1]
raw = sys.argv[2].strip()
data = {}
if raw:
    try:
        data = json.loads(raw)
    except Exception:
        data = {}

conv_id = data.get("conversationId") or data.get("sessionId") or "antigravity-main"
tool_name = data.get("toolName") or data.get("tool") or ""
last_input = (data.get("lastUserInput") or "").strip()
if last_input:
    last_input = re.sub(r"<USER_REQUEST>|</USER_REQUEST>|@\[Quote\]|\[Attachment[^\]]*\]", "", last_input)
    last_input = re.sub(r"\s+", " ", last_input).strip(" ，。、：:,.!?！？")
    if len(last_input) > 24:
        last_input = last_input[:24] + "…"

task_label = last_input or f"Antigravity ({conv_id[:6]})"
fully_idle = data.get("fullyIdle")

if event == "Stop":
    if fully_idle is False:
        status, title, detail = "running", task_label, "后台任务运行中"
    else:
        status, title, detail = "done", task_label, "任务已完成"
elif event == "PreToolUse":
    status = "running"
    title = task_label
    detail = f"调用 {tool_name}" if tool_name else "执行工具操作"
elif event == "SessionStart":
    status, title, detail = "running", task_label, "会话开始"
elif event == "PreInvocation":
    status, title, detail = "running", task_label, "思考规划中"
elif event == "PostInvocation":
    status, title, detail = "running", task_label, "整理结果中"
else:
    status, title, detail = "running", task_label, tool_name or "工作中"

print(json.dumps({
    "id": f"agy-{conv_id[:12]}",
    "agent": "Antigravity",
    "status": status,
    "title": title,
    "detail": detail,
    "appBundleId": "com.google.antigravity"
}, ensure_ascii=False))
PY
)
  if [[ -n "$PAYLOAD" ]]; then
    post_status "$PAYLOAD"
  fi
  # Antigravity hook contract requires valid JSON on stdout
  echo "{}"
  exit 0
fi

if [[ "${1:-}" == "--codex" ]]; then
  RAW_JSON="${2:-}"
  PAYLOAD=$(/usr/bin/python3 - "$RAW_JSON" << 'PY'
import json, sys

raw = sys.argv[1].strip()
data = {}
if raw:
    try:
        data = json.loads(raw)
    except Exception:
        data = {}

thread_id = data.get("thread-id") or data.get("thread_id") or "codex-main"
msg = data.get("last-assistant-message") or data.get("type") or "本轮执行完成"
if isinstance(msg, str) and len(msg) > 64:
    msg = msg[:64] + "…"

print(json.dumps({
    "id": f"codex-{str(thread_id)[:12]}",
    "agent": "Codex",
    "status": "done",
    "title": "Codex 完成响应",
    "detail": str(msg),
}, ensure_ascii=False))
PY
)
  if [[ -n "$PAYLOAD" ]]; then
    post_status "$PAYLOAD"
  fi
  exit 0
fi

AGENT="custom"
STATUS="running"
TITLE="Agent 工作中"
DETAIL=""
ID=""

while [[ $# -gt 0 ]]; do
  case "$1" in
    --agent) AGENT="${2:-custom}"; shift 2 ;;
    --status) STATUS="${2:-running}"; shift 2 ;;
    --title) TITLE="${2:-Agent 工作中}"; shift 2 ;;
    --detail) DETAIL="${2:-}"; shift 2 ;;
    --id) ID="${2:-}"; shift 2 ;;
    *) shift ;;
  esac
done

PAYLOAD=$(/usr/bin/python3 - "$ID" "$AGENT" "$STATUS" "$TITLE" "$DETAIL" << 'PY'
import json, sys
sid, agent, status, title, detail = sys.argv[1:6]
obj = {"agent": agent, "status": status, "title": title, "detail": detail}
if sid:
    obj["id"] = sid
print(json.dumps(obj, ensure_ascii=False))
PY
)
post_status "$PAYLOAD"
