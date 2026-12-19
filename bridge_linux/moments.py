"""Text-only Moments publishing in the same single writer as chat delivery."""
import subprocess
import time

from .atspi import (_action, _bounds, _clear, _click_action_index, _editable,
                    _text_value, _wait_text, _walk)

FRAMES = {"朋友圈", "Moments"}
POST = {"发表", "Post"}
MENU = {"发表文字", "发表文字动态", "Post Text"}


def unique(nodes, role, names):
    matches = [r.node for r in nodes if r.role == role and r.name in names]
    if len(matches) != 1:
        raise ValueError("ambiguous_control")
    return matches[0]


def wait_for(find):
    end = time.monotonic() + 2
    while True:
        try:
            return find()
        except ValueError:
            if time.monotonic() >= end:
                raise
            time.sleep(.12)


def click(node):
    index = _click_action_index(node)
    if index is None or not _action(node).do_action(index):
        raise ValueError("action_failed")


def editors(frame):
    return [r.node for r in _walk(frame) if r.role in ("text", "entry")
            and _editable(r.node) is not None]


def prepare(app, text):
    tree = list(_walk(app))
    if not any(r.role == "frame" and r.name in FRAMES for r in tree):
        click(unique(tree, "push button", FRAMES))
    frame = wait_for(lambda: unique(_walk(app), "frame", FRAMES))
    if editors(frame):
        raise ValueError("existing_draft")
    post = unique(_walk(frame), "push button", POST)
    x, y, w, h = _bounds(post)
    if min(x, y) < 0 or min(w, h) <= 0:
        raise ValueError("hidden_button")
    # WeChat offers text-only publishing through the Post context menu.
    subprocess.run(["xdotool", "mousemove", str(x + w // 2), str(y + h // 2),
                    "click", "3"], check=True, timeout=3)
    click(wait_for(lambda: unique(_walk(app), "menu item", MENU)))

    def composer():
        if unique(_walk(app), "frame", FRAMES) != frame:
            raise ValueError("window_changed")
        fields = editors(frame)
        if len(fields) != 1:
            raise ValueError("ambiguous_editor")
        # Scope the submit button to the editor's closest container with Cancel.
        nodes = list(_walk(frame))
        path = next(r.path for r in nodes if r.node == fields[0])
        for depth in range(len(path) - 1, -1, -1):
            group = [r for r in nodes if r.path[:depth] == path[:depth]]
            if any(r.role == "push button" and r.name in {"Cancel", "取消"} for r in group):
                return fields[0], unique(group, "push button", POST)
        raise ValueError("missing_composer")

    field, submit = wait_for(composer)
    if not _clear(field):
        raise ValueError("existing_draft")
    _editable(field).set_text_contents(text)
    if not _wait_text(field, text, 1):
        raise ValueError("draft_mismatch")

    def submit_once():
        if composer() != (field, submit) or _text_value(field) != text:
            raise ValueError("editor_changed")
        click(submit)

    return submit_once


def poll(post, account, atspi, control, pid, active):
    identity = {"account": account}
    job = post("/api/moments/claim", dict(identity, publishOnly=True)).get("job")
    if not job or job.get("action") != "publish":
        return
    identity["id"] = job["id"]
    result = dict(identity, publishStatus="failed", error="unsupported")

    def allowed():
        return (active() and post("/api/moments/publish-gate", identity).get("allowed") is True)

    try:
        query = job["query"]
        text = query.get("text")
        if isinstance(text, str) and text.strip() and not query.get("image"):
            result["error"] = "permission_denied"
            with control.automatic_write():
                app = atspi.find_application()
                if app.get_process_id() == pid and allowed():
                    result["error"] = "editor_unavailable"
                    submit = prepare(app, text)
                    if allowed() and atspi.find_application() == app:
                        # A lost action response cannot prove WeChat did not post.
                        result.update(publishStatus="unconfirmed", error="")
                        submit()
    except Exception:
        # Never log the draft, and never retry a possibly committed action.
        if result["publishStatus"] == "unconfirmed":
            result["error"] = "submit_uncertain"
    post("/api/moments/complete", result)
