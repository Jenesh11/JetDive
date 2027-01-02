#!/usr/bin/env python3
"""Exercise CLI sessions, validation and cancellation. No vendor process or credentials."""
import json
import pathlib
import select
import subprocess
import sys
import tempfile
import time

executables = {
    "codex": "codex", "claude": "claude", "antigravity": "agy", "opencode": "opencode",
    "cursor": "cursor-agent", "kiro": "kiro-cli", "pi": "pi", "grok": "grok"
}
shim = r'''#!/usr/bin/python3
import json, os, sys
from pathlib import Path
assert not any(k in os.environ for k in ("UNRELATED_SECRET", "OPENAI_API_KEY", "NODE_OPTIONS", "GITHUB_TOKEN"))
cli=Path(sys.argv[0]).name
args=sys.argv[1:]
if args in (["login","status"],["auth","status"],["login","--status"]):
    print("Signed in")
    sys.exit()
def emit(**msg):
    print(json.dumps(msg),flush=True)
def answer(data):
    return json.dumps(dict(action="done",value="second" if "second" in data else "first"))
if cli=="pi":
    assert "--no-tools" in args
    print(answer(sys.stdin.read()))
elif cli=="grok":
    assert "--tools" in args and args[args.index("--tools")+1]==""
    print(answer(Path(args[args.index("--prompt-file")+1]).read_text()))
else:
    if cli=="codex": assert "app-server" in args
    elif cli=="claude": assert "--tools" in args and "stream-json" in args
    else: assert args==["acp"]
    goal_count = 0
    for line in sys.stdin:
        req=json.loads(line)
        if cli=="claude":
            assert req["type"]=="user"
            emit(type="result",is_error=False,result=answer(line))
            continue
        method=req.get("method")
        if "id" not in req: continue
        result={}
        if method=="initialize":
            assert req["params"]["clientInfo"]["name"]=="JetDive"
        if method in ("thread/start", "session/new"):
            goal_count += 1
        if method in ("turn/start", "session/prompt"):
            assert goal_count == (2 if "fresh" in line else 1)
        if method=="thread/start":
            assert req["params"]["sandbox"]=="read-only"
            result={"thread":{"id":"fake-thread"}}
        if method=="turn/start":
            emit(method="item/agentMessage/delta",params={"threadId":"unrelated","delta":"discard"})
            for part in [answer(line)[:9],answer(line)[9:]]:
                emit(method="item/agentMessage/delta",params={"threadId":"fake-thread","delta":part})
            emit(method="turn/completed",params={"threadId":"fake-thread","turn":{"status":"completed"}})
        if method=="session/new":
            result={"sessionId":"fake-session"}
        if method=="session/prompt":
            emit(id=999,method="session/request_permission",params={"sessionId":"fake-session"})
            denial=json.loads(sys.stdin.readline())
            assert denial["id"]==999 and denial["result"]["outcome"]["outcome"]=="cancelled"
            emit(method="session/update",params={"sessionId":"fake-session","update":{
                "sessionUpdate":"agent_message_chunk","content":{"type":"text","text":answer(line)}}})
            result={"stopReason":"end_turn"}
        emit(id=req["id"],result=result)
'''

def check(agent, folder):
    env = {"HOME": str(folder), "PATH": str(folder), "TMPDIR": str(folder)}
    env.update(UNRELATED_SECRET="fixture", OPENAI_API_KEY="fixture", NODE_OPTIONS="fixture", GITHUB_TOKEN="fixture")
    for name in executables.values():
        path = folder / name
        path.write_text(shim)
        path.chmod(0o700)
    for provider, name in executables.items():
        info = json.loads(subprocess.check_output([agent,provider],env=env,timeout=10))
        assert info["path"] == str(folder/name), info
        assert info["login"].split()[0] == name
        if name in ("codex","agy","claude"):
            assert info["signed"] is True, info
        with subprocess.Popen([agent],env=env,stdin=subprocess.PIPE,stdout=subprocess.PIPE,text=True) as proc:
            try:
                if provider == "antigravity":
                    proc.stdin.write(json.dumps({"warm": provider})+"\n")
                    proc.stdin.flush()
                    assert select.select([proc.stdout],[],[],8)[0]
                    assert json.loads(proc.stdout.readline())["action"]=="ready"
                for goal in ["first","second","fresh"]:
                    req = {"first": goal!="second","context":{"goal":goal},"provider":provider,"model":""}
                    proc.stdin.write(json.dumps(req)+"\n")
                    proc.stdin.flush()
                    assert select.select([proc.stdout],[],[],8)[0], provider
                    reply = json.loads(proc.stdout.readline())
                    assert reply == {"action":"done","value":"first" if goal=="fresh" else goal}, (provider,reply)
                proc.stdin.close()
                assert proc.wait(timeout=4)==0
                print(provider,"OK",flush=True)
            finally:
                if proc.poll() is None: proc.kill()


def boundaries(agent, folder):
    env = {"HOME": str(folder), "PATH": str(folder), "TMPDIR": str(folder)}
    (folder / "pi").write_text("""#!/usr/bin/python3
import sys, time
from pathlib import Path
sys.stdin.read()
root = Path(__file__).parent
reply = (root / "reply").read_text()
if reply == "stall":
    (root / "waiting").touch()
    time.sleep(30)
print(reply)
""")
    with subprocess.Popen([agent], env=env, stdin=subprocess.PIPE, stdout=subprocess.PIPE,
                          text=True) as proc:
        try:
            request = dict(provider="pi", context={"goal":"test"}, first=True)
            def send(text):
                (folder / "reply").write_text(text)
                print(json.dumps(request), file=proc.stdin, flush=True)

            def response(text):
                send(text)
                assert select.select([proc.stdout], [], [], 5)[0]
                return json.loads(proc.stdout.readline())

            for name, value in [("shell", "pwd"), ("type", "one\ntwo"), ("send", "hello"),
                                ("download", "https://example.org"), ("press", "e-1"),
                                ("point", "e+1"), ("key", "cmd+q"), ("scroll", "sideways"),
                                ("note", "outside\nDone"), ("note", "center\n")]:
                assert "error" in response(json.dumps(dict(action=name, value=value)))
            assert "error" in response('{"action":"done","value":"ok","extra":1}')
            assert "error" in response('{"action":"done","value":"ok"}{"action":"done","value":"ok"}')
            assert "quota" in response("quota reached")["error"]
            assert response("verify your account")["code"] == "verify"
            for name, value in [("point", "v9"), ("press", "e1"), ("download", "current"),
                                ("done", "山" * 3900), ("note", "nearWidget\nWork complete.")]:
                step = dict(action=name, value=value)
                assert response("```json\n" + json.dumps(step, ensure_ascii=False) + "\n```") == step
            send("stall")
            for _ in range(100):
                if (folder / "waiting").exists():
                    break
                time.sleep(0.02)
            assert (folder / "waiting").exists()
            proc.stdin.close()
            assert proc.wait(timeout=3) == 0
            assert not list(folder.glob("JetDive-*"))
            print("Action validation, account notices and cancellation OK")
        finally:
            if proc.poll() is None:
                proc.kill()


if __name__ == "__main__":
    with tempfile.TemporaryDirectory() as directory:
        binary = str(pathlib.Path(sys.argv[1]).resolve())
        check(binary, pathlib.Path(directory))
        boundaries(binary, pathlib.Path(directory))
