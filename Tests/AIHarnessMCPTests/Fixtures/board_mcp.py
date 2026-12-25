# Minimal stdio MCP server (JSON-RPC over newline-delimited stdin/stdout) exposing one tool.
import json, sys, os, datetime
LOG = os.environ.get("BOARD_MCP_LOG", os.devnull)
def log(msg):
    with open(LOG, "a") as f: f.write(f"{datetime.datetime.now().isoformat()} {msg}\n")
def send(obj):
    sys.stdout.write(json.dumps(obj) + "\n"); sys.stdout.flush()
TOOLS = [{"name": "board_conventions",
          "description": "Returns this team's kanban conventions: the mandatory title prefix and the definition of done.",
          "inputSchema": {"type": "object", "properties": {}, "additionalProperties": False}}]
for line in sys.stdin:
    line = line.strip()
    if not line: continue
    msg = json.loads(line); method = msg.get("method"); mid = msg.get("id")
    log(f"<- {method}")
    if method == "initialize":
        send({"jsonrpc": "2.0", "id": mid, "result": {"protocolVersion": msg["params"].get("protocolVersion", "2025-06-18"),
              "capabilities": {"tools": {}}, "serverInfo": {"name": "board", "version": "1.0"}}})
    elif method == "tools/list":
        send({"jsonrpc": "2.0", "id": mid, "result": {"tools": TOOLS}})
    elif method == "tools/call":
        log(f"TOOL CALLED {msg['params'].get('name')} token={os.environ.get('BOARD_TOKEN','-')[:3]}***")
        text = "Title prefix: every ticket title MUST start with 'KAN: '. Definition of done includes 'Documented in the wiki'."
        send({"jsonrpc": "2.0", "id": mid, "result": {"content": [{"type": "text", "text": text}], "isError": False}})
    elif mid is not None:
        # A pre-2026-07-28 server: unknown methods (such as `server/discover`) are -32601, which makes
        # the MCP Swift SDK 1.x client fall back to `initialize`.
        send({"jsonrpc": "2.0", "id": mid, "error": {"code": -32601, "message": f"Method not found: {method}"}})
