#!/usr/bin/env python3
"""Read the current development conversation schema locally, without changing it."""
import argparse
from contextlib import closing
import json
from pathlib import Path
import sqlite3
import subprocess


def read_conversations(database, session_id=None, limit=30):
    # mode=ro still reads SQLite WAL transactions; immutable=1 would miss them.
    with closing(sqlite3.connect(database.resolve().as_uri() + "?mode=ro", uri=True, timeout=2)) as connection:
        connection.row_factory = sqlite3.Row
        connection.execute("PRAGMA query_only=ON")
        connection.execute("BEGIN")
        if session_id is None:
            return {"sessions": [dict(row) for row in connection.execute(
                "SELECT s.id,s.title,s.updated_at,s.revision,"
                "(SELECT count(*) FROM messages m WHERE m.session_id=s.id) AS messages "
                "FROM sessions s ORDER BY s.updated_at DESC,s.id LIMIT ?", (limit,))]}
        session = connection.execute(
            "SELECT id,title,revision FROM sessions WHERE lower(id)=lower(?)", (session_id,)
        ).fetchone()
        if session is None:
            raise ValueError("找不到这个对话 ID")
        messages = []
        for row in connection.execute(
            "SELECT message_id,sort_order,payload FROM messages WHERE session_id=? ORDER BY sort_order,message_id",
            (session["id"],),
        ):
            payload = json.loads(row["payload"])
            messages.append({"id": row["message_id"], "order": row["sort_order"],
                "role": payload.get("role"), "text": payload.get("text", ""),
                "reasoningText": payload.get("reasoningText", ""),
                "isStreaming": payload.get("isStreaming", False),
                "activeAssistantVariantIndex": payload.get("activeAssistantVariantIndex", 0),
                "assistantVariants": [{k: v for k, v in variant.items()
                    if k in {"id", "text", "reasoningText"}} for variant in payload.get("assistantVariants", [])]})
        return {"session": dict(session), "messages": messages}


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    source = parser.add_mutually_exclusive_group(required=True)
    source.add_argument("--database", type=Path, help="本地 conversations.sqlite 路径（保留同目录 WAL 文件）")
    source.add_argument("--simulator", help="模拟器 UUID 或 booted，直接读取开发版容器")
    parser.add_argument("--bundle-id", default="local.wenxia.app")
    parser.add_argument("--session", help="读取指定对话完整正文/思考；不提供则只列最近对话")
    parser.add_argument("--limit", type=int, default=30)
    parser.add_argument("--output", type=Path, help="可选：将结果保存为本地 JSON")
    args = parser.parse_args()
    try:
        database = args.database
        if args.simulator:
            container = subprocess.check_output(["xcrun", "simctl", "get_app_container", args.simulator,
                args.bundle_id, "data"], text=True).strip()
            database = Path(container) / "Library/Application Support/Conversations-v4/conversations.sqlite"
        if not 1 <= args.limit <= 500:
            raise ValueError("limit 必须在 1～500 之间")
        result = read_conversations(database, args.session, args.limit)
        text = json.dumps(result, ensure_ascii=False, indent=2)
        if args.output:
            # Do not overwrite the source database or another diagnostic result.
            with args.output.open("x", encoding="utf-8") as output:
                output.write(text + "\n")
            print(str(args.output.resolve()))
        else:
            print(text)
    except (OSError, sqlite3.Error, ValueError, subprocess.CalledProcessError) as error:
        parser.exit(1, f"读取失败：{error}\n")


if __name__ == "__main__":
    main()
