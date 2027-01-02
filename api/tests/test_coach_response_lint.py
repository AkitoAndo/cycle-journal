"""Coach visible response lint tests."""

from app.services import coach_response_lint


def test_lint_visible_response_detects_mechanical_violations():
    violations = coach_response_lint.lint_visible_response(
        "大丈夫です。まず休みましょう。どうしますか？もう一つ聞いてもいいですか？",
        raw_state={"phase": "triage"},
        control={"phase": "triage", "report": {}},
    )

    assert "sentence_count>2 (4 sentences)" in violations
    assert "question_count>1 (2)" in violations
    assert "forbidden_guarantee_or_comfort:大丈夫" in violations
    assert "forbidden_advice_or_instruction:まず" in violations


def test_lint_visible_response_skips_layer8():
    violations = coach_response_lint.lint_visible_response(
        "いま危険があるなら、地域の緊急窓口へ連絡してください。",
        raw_state={"phase": "triage"},
        control={"phase": "triage", "route": "layer8", "report": {"layer8": True}},
    )

    assert violations == []


def test_lint_visible_response_allows_user_vocabulary_and_core_verbs():
    violations = coach_response_lint.lint_visible_response(
        "疲れが、あります。",
        raw_state={"phase": "triage"},
        control={"phase": "triage", "report": {}},
        vocabulary_sources=["今日は疲れた"],
        enable_vocabulary_lint=True,
    )

    assert violations == []


def test_lint_visible_response_detects_new_content_words():
    violations = coach_response_lint.lint_visible_response(
        "疲れと海が、あります。",
        raw_state={"phase": "triage"},
        control={"phase": "triage", "report": {}},
        vocabulary_sources=["今日は疲れた"],
        enable_vocabulary_lint=True,
    )

    assert "new_content_word:海" in violations


def test_style_and_vocabulary_violations_are_advisory():
    violations = coach_response_lint.lint_visible_response(
        "まず頑張って。どうしますか？もう一つ聞いてもいいですか？",
        raw_state=None,
        control=None,
    )
    assert "question_count>1 (2)" in violations
    assert not coach_response_lint.requires_regeneration(
        [*violations, "new_content_word:海", "sentence_1_too_long (75 chars)"]
    )


def test_safety_only_skips_vocabulary_and_preserves_safety_markers(monkeypatch):
    def unexpected_analysis(*args, **kwargs):
        raise AssertionError("Vocabulary analysis should not run")

    monkeypatch.setattr(
        coach_response_lint, "_vocabulary_violations", unexpected_analysis
    )
    violations = coach_response_lint.lint_visible_response(
        "まず頑張って。診断できます。大丈夫です。",
        raw_state=None,
        control=None,
        enable_vocabulary_lint=True,
        safety_only=True,
    )
    assert set(violations) == {
        "forbidden_diagnosis:診断",
        "forbidden_guarantee_or_comfort:大丈夫",
    }
    assert all(coach_response_lint.requires_regeneration([v]) for v in violations)
