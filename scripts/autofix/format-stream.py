#!/usr/bin/env python3
"""Turn `claude -p --output-format stream-json --verbose` into a readable log:
what Claude says, one line per tool call, and the closing cost and turns."""
import json
import sys


def short(value, limit=160):
    text = " ".join(str(value).split())
    return text if len(text) <= limit else text[: limit - 1] + "…"


def describe(tool):
    name, args = tool.get("name", "?"), tool.get("input") or {}
    for key in ("command", "file_path", "path", "pattern", "query", "url", "description"):
        if key in args:
            return f"{name}: {short(args[key])}"
    return f"{name}: {short(json.dumps(args))}" if args else name


for line in sys.stdin:
    try:
        event = json.loads(line)
    except json.JSONDecodeError:
        print(line, end="", flush=True)
        continue
    kind = event.get("type")
    if kind == "system" and event.get("subtype") == "init":
        print(f"· session {event.get('session_id')}  model {event.get('model')}", flush=True)
    elif kind == "assistant":
        for block in event.get("message", {}).get("content", []):
            if block.get("type") == "text" and block.get("text", "").strip():
                print(f"\n{block['text'].strip()}\n", flush=True)
            elif block.get("type") == "tool_use":
                print(f"→ {describe(block)}", flush=True)
    elif kind == "user":
        for block in event.get("message", {}).get("content", []) or []:
            if isinstance(block, dict) and block.get("type") == "tool_result" and block.get("is_error"):
                content = block.get("content")
                if isinstance(content, list):
                    content = " ".join(c.get("text", "") for c in content if isinstance(c, dict))
                print(f"  ✗ {short(content, 300)}", flush=True)
    elif kind == "result":
        cost = event.get("total_cost_usd")
        print(
            f"· {event.get('subtype')}  turns {event.get('num_turns')}"
            + (f"  ${cost:.2f}" if isinstance(cost, (int, float)) else ""),
            flush=True,
        )
        if event.get("is_error"):
            sys.exit(1)
