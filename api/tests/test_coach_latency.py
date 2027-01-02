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


async def test_first_sentence_precedes_completion():
    async def parts():
        yield "hello!"
        yield " second?\n<con"
        yield "trol>private!"

    sentences = coach._checked_sentences(parts(), None)
    assert await anext(sentences) == ("hello!", "hello!")
    assert (await anext(sentences))[0] == "hello! second?"
    prefix, raw = await anext(sentences)
    assert prefix is None
    assert coach._visible(raw) == "hello! second?"


async def test_late_safety_failure_keeps_only_sent_prefix():
    async def parts():
        yield "聞いているよ。大丈"
        yield "夫です。"

    safe, final = [item async for item in coach._checked_sentences(parts(), None)]
    assert safe[0] == "聞いているよ。"
    assert final[0] is None
    result = await coach._generate_linted_coach_response(
        body=coach.CoachRequest(message="test"),
        history=[],
        diary_content=None,
        context_block=None,
        system_prompt="test",
        prompt_config={},
        raw_state=None,
        initial=final[1],
        emitted=safe[0],
    )
    assert result["visible_response_text"] == safe[0]
    assert result["coach_control"] is None
