import pytest

from app.services.coach_routing import route_config

PRO = "gemini-2.5-pro"
FLASH = "gemini-2.5-flash"
CONFIG = {
    "use_gemini_fallback": True,
    "use_langgraph": False,
    "gemini_model_coach": PRO,
    "gemini_model_quick": FLASH,
}


def test_routine_turn_uses_flash_without_mutating_deployment():
    config = {**CONFIG, "temperature": 0.3}
    routed = route_config(config, "今日は疲れた", [], None)
    assert routed == {**config, "gemini_model_coach": FLASH}
    assert config["gemini_model_coach"] == PRO


@pytest.mark.parametrize(
    ("message", "state"),
    [
        ("もっと深掘りしたい", None),
        ("相談" * 150, None),
        ("そう", {"phase": "4_命名"}),
        ("そう", {"route": "reflection"}),
        ("そう", {"layer8": True}),
        ("そう", {"items": [{"text": "仕事"}, {"text": "家庭"}]}),
    ],
)
def test_complex_turn_uses_pro(message, state):
    assert route_config(CONFIG, message, [], state)["gemini_model_coach"] == PRO


def test_follow_up_uses_recent_user_context_only():
    history = [{"role": "user", "content": "職場で板挟みになっている"}]
    assert route_config(CONFIG, "そう", history, None)["gemini_model_coach"] == PRO
    history += [
        {"role": "user", "content": "おはよう"},
        {"role": "user", "content": "今日は晴れ"},
        {"role": "assistant", "content": "掘り下げたいですか"},
    ]
    assert route_config(CONFIG, "そう", history, None)["gemini_model_coach"] == FLASH


@pytest.mark.parametrize(
    "override",
    [
        {"use_gemini_fallback": False},
        {"use_langgraph": True},
        {"gemini_model_coach": "custom"},
        {"gemini_model_quick": "custom"},
    ],
)
def test_explicit_overrides_are_preserved(override):
    config = {**CONFIG, **override}
    assert route_config(config, "hello", [], None) == config
