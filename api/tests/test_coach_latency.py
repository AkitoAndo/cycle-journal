import asyncio
import threading

from app.routers import coach
from app.services import coach_service


async def test_context_reads_overlap(monkeypatch):
    barrier = asyncio.Barrier(2)

    async def history(ref):
        await barrier.wait()
        return [{"role": "user", "content": "hello"}]

    async def memory(db, *, user_id, current_session_id):
        await barrier.wait()
        return "summary"

    monkeypatch.setattr(coach, "_load_history", history)
    monkeypatch.setattr(coach.context_service, "build_context_block", memory)
    async with asyncio.timeout(2):
        result = await coach._load_context(None, None, "u", "s")
    assert result == ([{"role": "user", "content": "hello"}], "summary")


async def test_model_calls_leave_event_loop_free(monkeypatch):
    loop_thread = threading.get_ident()

    def generate(*args):
        assert threading.get_ident() != loop_thread
        return "ok"

    monkeypatch.setattr(coach_service, "_chat_gemini", generate)
    monkeypatch.setattr(coach_service, "_chat_claude", generate)
    monkeypatch.setattr(coach_service, "_quick_text", generate)
    for gemini in (True, False):
        config = {"use_gemini_fallback": gemini}
        assert await coach_service.chat("test", config=config) == "ok"
    assert await coach_service.quick_text("test") == "ok"


def test_rule_logging_excludes_content():
    assert coach._rule_family("new_content_word:private") == "new_content_word"
    assert coach._rule_family("forbidden_phrase:private") == "forbidden"
    assert coach._rule_family("private") == "other"
