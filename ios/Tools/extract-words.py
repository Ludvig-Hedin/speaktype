"""Counts the words Ludvig himself wrote: his sent iMessages/SMS and his own messages to
Claude and Codex. Writes only word counts (never message text) to the output file.
Usage: python3 -I ios/Tools/extract-words.py <out.json>  (keep the output out of git)"""
import glob, json, os, re, sqlite3, sys
from collections import Counter

HOME = os.path.expanduser("~")
WHOLE = re.compile(r"[A-Za-zÅÄÖåäöÉéÜü]+")
counts = Counter()        # lowercase word -> count
capital = Counter()       # lowercase word -> times written with a capital mid-sentence
mixed = Counter()         # lowercase word -> times written with capitals inside (iOS, GitHub)
sources = Counter()

def add(text, source):
    if not text:
        return
    # Whole typed words only: a chunk between spaces that is letters, maybe with punctuation
    # around it. Links, code, ids and paths fall out.
    text = re.sub(r"`[^`]*`", " ", text)
    sources[source] += 1
    previous_end = True
    for chunk in text.split():
        word = chunk.strip(".,!?:;\"'()[]{}…*-–—«»“”")
        ends = chunk.rstrip("\"')]”*").endswith((".", "!", "?"))
        if word and WHOLE.fullmatch(word) and len(word) <= 30:
            lower = word.lower()
            counts[lower] += 1
            if word[0].isupper() and not previous_end:
                capital[lower] += 1
            if any(c.isupper() for c in word[1:]):
                mixed[lower] += 1
        previous_end = ends

def attributed_text(blob):
    """The plain string inside an NSAttributedString typedstream."""
    if not blob:
        return None
    start = blob.find(b"NSString")
    if start < 0:
        return None
    i = start + len(b"NSString") + 5
    if i >= len(blob):
        return None
    length = blob[i]
    i += 1
    if length == 0x81:
        length = int.from_bytes(blob[i:i + 2], "little"); i += 2
    elif length == 0x82:
        length = int.from_bytes(blob[i:i + 4], "little"); i += 4
    return blob[i:i + length].decode("utf-8", errors="ignore")

# 1. Sent iMessages and SMS.
db = sqlite3.connect(f"file:{HOME}/Library/Messages/chat.db?mode=ro", uri=True)
for text, body in db.execute("select text, attributedBody from message where is_from_me = 1"):
    add(text or attributed_text(body), "messages")

# 2. His own messages to Claude (Claude Code transcripts, also T3 threads).
def user_text(content):
    if isinstance(content, str):
        return content
    if isinstance(content, list):
        return " ".join(part.get("text", "") for part in content
                        if isinstance(part, dict) and part.get("type") == "text")
    return ""

def clean(text):
    # Only short messages he typed himself; long ones are pasted or written by agents.
    if len(text) > 800 or text.lstrip().startswith(("Delegated task", "Note:", "Owner request", "[Subagent")):
        return ""
    text = re.sub(r"<(pasted_content|system-reminder|t3_context|command-[a-z]+|local-command-[a-z]+|task-notification)[^>]*>.*?</\1>", " ", text, flags=re.S)
    if text.lstrip().startswith(("<", "[", "{", "Caveat:", "This session is being continued")):
        return ""
    return text

seen = set()
for path in glob.glob(f"{HOME}/.claude/projects/*/*.jsonl"):
    with open(path, errors="ignore") as handle:
        for line in handle:
            if '"type":"user"' not in line:
                continue
            try:
                entry = json.loads(line)
            except ValueError:
                continue
            if entry.get("isMeta") or entry.get("toolUseResult") is not None:
                continue
            text = clean(user_text(entry.get("message", {}).get("content")))
            if text and text not in seen and len(text) < 4000:
                seen.add(text)
                add(text, "claude")

# 3. His own messages to Codex.
for path in glob.glob(f"{HOME}/.codex/sessions/**/*.jsonl", recursive=True):
    with open(path, errors="ignore") as handle:
        for line in handle:
            if '"role":"user"' not in line:
                continue
            try:
                entry = json.loads(line)
            except ValueError:
                continue
            payload = entry.get("payload", entry)
            if payload.get("role") != "user":
                continue
            text = clean(" ".join(part.get("text", "") for part in payload.get("content", [])
                                  if isinstance(part, dict) and part.get("type") in ("input_text", "text")))
            if text and text not in seen and len(text) < 4000:
                seen.add(text)
                add(text, "codex")

json.dump({"counts": counts, "capital": capital, "mixed": mixed}, open(sys.argv[1], "w"), ensure_ascii=False)
print("sources", dict(sources), "distinct words", len(counts), "total words", sum(counts.values()))
