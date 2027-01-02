"""Choose the coach model locally, once per turn, without a classifier call."""

from typing import Any

from app.config import settings
from app.services.coach_phase_service import normalize_state

# Initial heuristics for long first messages and follow-ups in a complex thread.
_LONG_MESSAGE_CHARS = 300
_RECENT_USER_CHARS = 600
_DEEP_PHASES = {"space", "naming", "reflection", "layer8", "boundary"}
_DEPTH_CUES = (
    "深掘り",
    "掘り下げ",
    "じっくり",
    "根本",
    "葛藤",
    "板挟み",
    "トラウマ",
    "生きづら",
    "立ち直れ",
    "限界",
    "どうしたらいいかわから",
    "どうすればいいかわから",
    "deep dive",
    "in depth",
)


def _needs_pro(message: str, history: list[dict[str, str]], raw_state: Any) -> bool:
    state = normalize_state(raw_state)
    if (
        state["phase"] in _DEEP_PHASES
        or state["route"] in _DEEP_PHASES
        or state["layer8"]
        or len(state["items"]) > 1
    ):
        return True

    # A short follow-up may refer to the previous concern. Do not use assistant
    # prose as a depth signal or let distant topics affect the whole session.
    recent = [item["content"] for item in history if item["role"] == "user"][-2:]
    texts = [s.strip().casefold() for s in [*recent, message]]
    return (
        any(len(s) >= _LONG_MESSAGE_CHARS for s in texts)
        or sum(map(len, texts)) >= _RECENT_USER_CHARS
        or any(cue in text for text in texts for cue in _DEPTH_CUES)
    )


def route_config(
    config: dict[str, Any],
    message: str,
    history: list[dict[str, str]],
    raw_state: Any,
) -> dict[str, Any]:
    """Route only the standard Pro/Flash pair; respect custom model deployments."""
    routed = config.copy()
    coach = config.get("gemini_model_coach") or settings.gemini_model_coach
    quick = config.get("gemini_model_quick") or settings.gemini_model_quick
    if (
        config.get("use_gemini_fallback", settings.use_gemini_fallback)
        and not config.get("use_langgraph", settings.use_langgraph)
        and coach == "gemini-2.5-pro"
        and quick == "gemini-2.5-flash"
    ):
        routed["gemini_model_coach"] = (
            coach if _needs_pro(message, history, raw_state) else quick
        )
    return routed
