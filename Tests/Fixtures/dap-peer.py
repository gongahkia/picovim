#!/usr/bin/env python3
"""A tiny Debug Adapter Protocol peer for tests: it launches nothing, stops
once at a breakpoint in the file named by the launch's `program`, and
answers threads, stack traces, scopes and variables from fixed data.
Continue ends the session."""

import json
import sys

seq = 0
program = ""


def send(message):
    global seq
    seq += 1
    message["seq"] = seq
    body = json.dumps(message).encode()
    sys.stdout.buffer.write(b"Content-Length: %d\r\n\r\n" % len(body) + body)
    sys.stdout.buffer.flush()


def event(name, body=None):
    send({"type": "event", "event": name, "body": body or {}})


def respond(request, body=None):
    send({"type": "response", "request_seq": request["seq"], "command": request["command"],
          "success": True, "body": body or {}})


def read():
    length = 0
    while True:
        line = sys.stdin.buffer.readline()
        if not line:
            return None
        line = line.strip()
        if not line:
            break
        if line.lower().startswith(b"content-length:"):
            length = int(line.split(b":")[1])
    return json.loads(sys.stdin.buffer.read(length))


VARIABLES = {
    1: [{"name": "count", "value": "42", "type": "integer", "variablesReference": 0},
        {"name": "point", "value": "{x=1, y=2}", "type": "table", "variablesReference": 2}],
    2: [{"name": "x", "value": "1", "type": "integer", "variablesReference": 0},
        {"name": "y", "value": "2", "type": "integer", "variablesReference": 0}],
    3: [{"name": "argv", "value": "{}", "type": "table", "variablesReference": 0}],
}


def frames():
    source = {"name": program.rsplit("/", 1)[-1], "path": program}
    return [{"id": 1000, "name": "inner", "line": 3, "column": 1, "source": source},
            {"id": 1001, "name": "main", "line": 1, "column": 1, "source": source}]


while True:
    message = read()
    if message is None:
        break
    if message.get("type") != "request":
        continue
    command = message["command"]
    arguments = message.get("arguments") or {}
    if command == "initialize":
        respond(message, {"supportsConfigurationDoneRequest": True, "supportsConditionalBreakpoints": True,
                          "supportsSetVariable": True})
    elif command == "launch":
        program = arguments.get("program", "")
        respond(message)
        event("initialized")
    elif command == "configurationDone":
        respond(message)
        event("stopped", {"reason": "breakpoint", "threadId": 1, "allThreadsStopped": True})
    elif command == "threads":
        respond(message, {"threads": [{"id": 1, "name": "Main Thread"}]})
    elif command == "stackTrace":
        respond(message, {"stackFrames": frames(), "totalFrames": 2})
    elif command == "scopes":
        reference = 1 if arguments.get("frameId") == 1000 else 3
        respond(message, {"scopes": [{"name": "Locals", "variablesReference": reference, "expensive": False}]})
    elif command == "variables":
        respond(message, {"variables": VARIABLES.get(arguments.get("variablesReference"), [])})
    elif command in ("setVariable", "setExpression"):
        # An expression names x or y; a variable is found in what holds it.
        name = arguments.get("name") or arguments.get("expression", "").split(".")[-1]
        holder = VARIABLES.get(arguments.get("variablesReference", 2), [])
        found = [v for v in holder if v["name"] == name]
        if found and arguments.get("value") != "bad":
            found[0]["value"] = arguments["value"]
            respond(message, {"value": arguments["value"]})
        else:
            send({"type": "response", "request_seq": message["seq"], "command": command, "success": False,
                  "message": "not a value"})
    elif command == "setBreakpoints":
        # Line 2 is refused, so a rejected breakpoint can be seen.
        points = [{"verified": p["line"] != 2, "line": p["line"], "message": "no code here"}
                  for p in arguments.get("breakpoints", [])]
        respond(message, {"breakpoints": points})
    elif command == "evaluate":
        expression = arguments.get("expression")
        if expression == "missing":
            send({"type": "response", "request_seq": message["seq"], "command": command, "success": False,
                  "message": "missing is not defined"})
        elif expression == "point":
            respond(message, {"result": "{x=1, y=2}", "type": "table", "variablesReference": 2})
        else:
            respond(message, {"result": f"{expression} is {arguments.get('context')}", "variablesReference": 0})
    elif command == "continue":
        respond(message, {"allThreadsContinued": True})
        event("terminated")
    elif command == "disconnect":
        respond(message)
        break
    else:
        respond(message)
