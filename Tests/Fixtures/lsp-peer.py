"""Disposable stdio test peer for Neovim's built-in LSP client."""
import json
import sys


def send(message):
    data = json.dumps(dict(jsonrpc="2.0", **message)).encode("utf-8")
    sys.stdout.buffer.write(f"Content-Length: {len(data)}\r\n\r\n".encode("ascii") + data)
    sys.stdout.buffer.flush()


def main():
    opened = None
    while True:
        fields = {}
        while True:
            line = sys.stdin.buffer.readline()
            if not line:
                return
            if not line.strip():
                break
            key, _, value = line.partition(b":")
            fields[key.lower()] = value.strip()
        message = json.loads(sys.stdin.buffer.read(int(fields[b"content-length"])))
        method = message.get("method")
        if method == "exit":
            return
        if method == "textDocument/didOpen":
            opened = message["params"]["textDocument"]
            # Only files that ask for it get a diagnostic, on that word.
            for row, line in enumerate(opened["text"].split("\n")):
                column = line.find("diagnose")
                if column >= 0:
                    span = {"start": {"line": row, "character": column},
                            "end": {"line": row, "character": column + len("diagnose")}}
                    send({"method": "textDocument/publishDiagnostics",
                          "params": {"uri": opened["uri"], "diagnostics": [
                              {"range": span, "severity": 1, "source": "fixture",
                               "message": "PicoVim fixture diagnostic"}]}})
                    break
        if method == "textDocument/didChange" and opened:
            changes = message["params"]["contentChanges"]
            if changes:
                opened = dict(opened, text=changes[-1]["text"])
        if "id" not in message or not method:
            continue
        result = None
        if method == "initialize":
            result = {"capabilities": {"textDocumentSync": 1, "hoverProvider": True,
                                       "signatureHelpProvider": {"triggerCharacters": ["("]},
                                       "documentFormattingProvider": True,
                                       "foldingRangeProvider": True,
                                       "codeActionProvider": True}}
        elif method == "textDocument/hover" and opened:
            params = message["params"]
            if params["textDocument"]["uri"] == opened["uri"] and "greeting" in opened["text"]:
                result = {"contents": {"kind": "plaintext", "value": "Hover from PicoVim fixture"}}
        elif method == "textDocument/signatureHelp" and opened:
            # Only a call to pico_sig( has a signature, with its second parameter active.
            if "pico_sig(" in opened["text"]:
                result = {"signatures": [{"label": "pico_sig(first, second)",
                                          "documentation": "Joins two values.",
                                          "parameters": [{"label": "first"}, {"label": "second"}]}],
                          "activeSignature": 0, "activeParameter": 1}
        elif method == "textDocument/foldingRange" and opened:
            # Each line containing "begin" folds through the next "finish".
            result, starts = [], []
            for row, line in enumerate(opened["text"].split("\n")):
                if "begin" in line:
                    starts.append(row)
                elif "finish" in line and starts:
                    result.append({"startLine": starts.pop(), "endLine": row})
        elif method == "textDocument/codeAction" and opened:
            # A line containing "fixable" offers one quick fix; others none.
            row = message["params"]["range"]["start"]["line"]
            lines = opened["text"].split("\n")
            result = []
            if row < len(lines) and "fixable" in lines[row]:
                result = [{"title": "Fix it (PicoVim fixture)", "kind": "quickfix"}]
        elif method == "textDocument/formatting" and opened:
            # Formatting collapses runs of spaces, as one whole-document edit.
            text = opened["text"]
            lines = text.split("\n")
            formatted = "\n".join(" ".join(part for part in line.split(" ") if part) for line in lines)
            end = {"line": len(lines) - 1, "character": len(lines[-1])}
            result = [{"range": {"start": {"line": 0, "character": 0}, "end": end}, "newText": formatted}]
        send({"id": message["id"], "result": result})


if __name__ == "__main__":
    main()
