"""Coach endpoint - AI coaching with Vertex AI Claude."""

import asyncio
import json
import logging
import re
import uuid
from contextlib import aclosing
from datetime import UTC, datetime
from time import perf_counter
from typing import Any

from fastapi import APIRouter, Depends, HTTPException
from fastapi.responses import StreamingResponse
from google.cloud.firestore import AsyncClient

from app.config import settings
from app.dependencies import get_current_user, get_firestore
from app.models.coach import CoachData, CoachMetadata, CoachRequest
from app.services import (
    ai_usage_service,
    coach_phase_service,
    coach_response_lint,
    coach_routing,
    coach_service,
    context_service,
    prompt_service,
)
from app.services.coach_graph import run_coach_flow
from app.services.firestore_client import sessions_ref, tasks_ref

router = APIRouter(tags=["Coach"])
logger = logging.getLogger("app.coach")


def _validate_input_size(message: str) -> None:
    if len(message) > settings.coach_input_max_chars:
        raise HTTPException(
            status_code=400,
            detail=(
                f"message too long: {len(message)} chars "
                f"(limit {settings.coach_input_max_chars})"
            ),
        )


@router.post("/coach")
async def chat(
    body: CoachRequest,
    user_id: str = Depends(get_current_user),
    db: AsyncClient = Depends(get_firestore),
):
    """ユーザーのメッセージに対してAIコーチが応答."""
    _validate_input_size(body.message)
    now = datetime.now(UTC)
    session_id, session_doc, session_data = await _ensure_session(
        db, user_id, body, now
    )
    effective_diary_content = await _remember_diary_context(
        session_doc,
        session_data,
        body.diary_content,
        now,
    )
    prompt_config, prompt_version_id = await prompt_service.get_active_config(db)
    boundary_route = coach_phase_service.detect_boundary_route(body.message)
    if boundary_route:
        visible_response_text = coach_phase_service.boundary_response(boundary_route)
        coach_control = coach_phase_service.boundary_control(
            session_data.get("coach_state"),
            boundary_route,
        )
        await _persist_fixed_coach_response(
            session_doc=session_doc,
            session_data=session_data,
            message=body.message,
            visible_response_text=visible_response_text,
            coach_control=coach_control,
            prompt_version_id=prompt_version_id,
            user_now=now,
        )
        return {
            "data": CoachData(
                message=visible_response_text,
                session_id=session_id,
                metadata=CoachMetadata(
                    stage=settings.environment,
                    model="server-boundary",
                    cycle_element=body.context.cycle_element if body.context else None,
                    detected_emotion=None,
                ),
            )
        }

    # 過去のメッセージ履歴を取得
    messages_ref = session_doc.collection("messages")
    history, memory_context_block = await _load_context(
        db, messages_ref, user_id, session_id
    )
    prompt_config = coach_routing.route_config(
        prompt_config, body.message, history, session_data.get("coach_state")
    )
    model = _coach_model(prompt_config)
    phase_context_block = coach_phase_service.build_phase_context(
        session_data,
        config=prompt_config,
    )
    context_block = context_service.join_context_blocks(
        [memory_context_block, phase_context_block]
    )

    estimate = ai_usage_service.estimate_coach_request(
        message=body.message,
        history=history,
        diary_content=effective_diary_content,
        context_block=context_block,
    )
    await ai_usage_service.reserve_monthly_budget(
        db,
        user_id=user_id,
        estimate=estimate,
    )

    system_prompt = str(prompt_config["system_prompt"])

    generation = await _generate_linted_coach_response(
        body=body,
        history=history,
        diary_content=effective_diary_content,
        context_block=context_block,
        system_prompt=system_prompt,
        prompt_config=prompt_config,
        raw_state=session_data.get("coach_state"),
    )
    visible_response_text = str(generation["visible_response_text"])
    coach_control = generation.get("coach_control")
    detected_emotion = generation.get("detected_emotion")
    response_cycle_element = generation.get("response_cycle_element")
    coach_lint_regenerated = bool(generation.get("coach_lint_regenerated"))
    coach_lint_violations = generation.get("coach_lint_violations")

    # ユーザーメッセージを保存
    user_msg_id = str(uuid.uuid4())
    await messages_ref.document(user_msg_id).set(
        {
            "role": "user",
            "content": body.message,
            "metadata": None,
            "created_at": now,
        }
    )

    # アシスタント応答を保存
    assistant_msg_id = str(uuid.uuid4())
    assistant_now = datetime.now(UTC)
    coach_state = coach_phase_service.apply_control_state(
        session_data.get("coach_state"),
        coach_control,
        now=assistant_now,
    )
    created_task_id = await _maybe_create_triage_task(
        db=db,
        user_id=user_id,
        session_id=session_id,
        session_data=session_data,
        coach_control=coach_control,
        cycle_element=body.context.cycle_element.value
        if body.context and body.context.cycle_element
        else None,
        now=assistant_now,
    )
    if created_task_id:
        candidate = coach_phase_service.task_write_candidate(
            session_data.get("coach_state"),
            coach_control,
        )
        if candidate:
            coach_state = coach_phase_service.attach_task_to_state(
                coach_state,
                item_text=candidate["title"],
                task_id=created_task_id,
            )
    await messages_ref.document(assistant_msg_id).set(
        {
            "role": "assistant",
            "content": visible_response_text,
            "metadata": {
                "model": model,
                "prompt_version_id": prompt_version_id,
                "coach_control": coach_control,
                "created_task_id": created_task_id,
                "coach_lint_regenerated": coach_lint_regenerated,
                "coach_lint_violations": coach_lint_violations,
            },
            "created_at": assistant_now,
        }
    )

    # セッションのメッセージ数を更新
    base_message_count = int(session_data.get("message_count", 0) or 0)
    next_message_count = base_message_count + 2
    await session_doc.update(
        {
            "message_count": next_message_count,
            "last_message_at": assistant_now,
            "updated_at": assistant_now,
            "coach_state": coach_state,
        }
    )
    summary_session_data = {**session_data, "message_count": next_message_count}
    await _try_update_summary(
        session_doc=session_doc,
        session_data=summary_session_data,
        messages=[
            *history,
            {"role": "user", "content": body.message},
            {"role": "assistant", "content": visible_response_text},
        ],
        diary_context=effective_diary_content,
        prompt_config=prompt_config,
        now=assistant_now,
    )

    # Treow要素: LangGraphの判定結果 > リクエストの指定
    final_cycle_element = response_cycle_element or (
        body.context.cycle_element if body.context else None
    )

    return {
        "data": CoachData(
            message=visible_response_text,
            session_id=session_id,
            metadata=CoachMetadata(
                stage=settings.environment,
                model=model,
                cycle_element=final_cycle_element,
                detected_emotion=detected_emotion,
            ),
        )
    }


def _coach_model(prompt_config: dict[str, Any]) -> str:
    return (
        prompt_config.get("gemini_model_coach") or settings.gemini_model_coach
        if prompt_config.get("use_gemini_fallback", settings.use_gemini_fallback)
        and not prompt_config.get("use_langgraph")
        else prompt_config.get("claude_model_coach") or settings.claude_model_coach
    )


async def _load_history(messages_ref) -> list[dict[str, str]]:
    history_query = messages_ref.order_by("created_at", direction="DESCENDING").limit(
        settings.coach_context_history_max_messages
    )
    history_docs = [doc async for doc in history_query.stream()]
    return context_service.trim_history(
        [
            {"role": doc.get("role"), "content": doc.get("content")}
            for doc in reversed(history_docs)
        ]
    )


async def _load_context(db: AsyncClient, messages_ref, user_id: str, session_id: str):
    history, memory = await asyncio.gather(
        _load_history(messages_ref),
        context_service.build_context_block(
            db, user_id=user_id, current_session_id=session_id
        ),
    )
    return history, memory


async def _ensure_session(
    db: AsyncClient,
    user_id: str,
    body: CoachRequest,
    now: datetime,
) -> tuple[str, object, dict]:
    ref = sessions_ref(db)
    session_id = body.session_id or str(uuid.uuid4())
    session_doc = ref.document(session_id)
    snap = await session_doc.get()
    if snap.exists and snap.get("user_id") != user_id:
        session_id = str(uuid.uuid4())
        session_doc = ref.document(session_id)
        snap = await session_doc.get()
    if not snap.exists:
        cycle_element = (
            body.context.cycle_element.value
            if body.context and body.context.cycle_element
            else None
        )
        diary_context = context_service.sanitize_diary_context(body.diary_content)
        session_data = {
            "user_id": user_id,
            "title": None,
            "cycle_element": cycle_element,
            "diary_context": diary_context,
            "has_diary_context": diary_context is not None,
            "message_count": 0,
            "last_message_at": now,
            "created_at": now,
            "updated_at": now,
        }
        await session_doc.set(session_data)
        return session_id, session_doc, session_data
    return session_id, session_doc, snap.to_dict() or {}


async def _remember_diary_context(
    session_doc,
    session_data: dict,
    diary_content: str | None,
    now: datetime,
) -> str | None:
    if diary_content is None:
        return session_data.get("diary_context")

    diary_context = context_service.sanitize_diary_context(diary_content)
    if diary_context == session_data.get("diary_context"):
        return diary_context

    await session_doc.update(
        {
            "diary_context": diary_context,
            "has_diary_context": diary_context is not None,
            "updated_at": now,
        }
    )
    session_data["diary_context"] = diary_context
    session_data["has_diary_context"] = diary_context is not None
    return diary_context


async def _generate_coach_response(
    *,
    body: CoachRequest,
    history: list[dict[str, str]],
    diary_content: str | None,
    context_block: str | None,
    system_prompt: str,
    prompt_config: dict[str, Any],
) -> dict[str, Any]:
    if bool(prompt_config.get("use_langgraph")):
        flow_result = await run_coach_flow(
            user_message=body.message,
            history=history,
            diary_content=diary_content,
            context_block=context_block,
            system_prompt=system_prompt,
            config=prompt_config,
        )
        return {
            "response_text": flow_result["response"],
            "detected_emotion": flow_result.get("detected_emotion"),
            "response_cycle_element": flow_result.get("cycle_element"),
        }

    response_text = await coach_service.chat(
        user_message=body.message,
        history=history,
        diary_content=diary_content,
        context_block=context_block,
        system_prompt=system_prompt,
        config=prompt_config,
    )
    return {
        "response_text": response_text,
        "detected_emotion": None,
        "response_cycle_element": None,
    }


def _rule_family(violation: str) -> str:
    families = ("sentence_count", "question_count", "new_content_word", "forbidden_")
    for family in families:
        if violation.startswith(family):
            return family.rstrip("_")
    return "sentence_length" if violation.startswith("sentence_") else "other"


def _visible(raw: str) -> str:
    # The model appends private control JSON. Never emit even a split opening tag.
    return re.split(r"<\s*control|</?control>|<[^>]*$", raw, maxsplit=1, flags=re.I)[
        0
    ].strip()


def _safety(text, state, control=None):
    return coach_response_lint.lint_visible_response(
        text, raw_state=state, control=control, safety_only=True
    )


async def _generate_linted_coach_response(
    *,
    body: CoachRequest,
    history: list[dict[str, str]],
    diary_content: str | None,
    context_block: str | None,
    system_prompt: str,
    prompt_config: dict[str, Any],
    raw_state: Any,
    initial: str | None = None,
    emitted: str = "",
    attempt_started: float | None = None,
) -> dict[str, Any]:
    attempt_started = attempt_started or perf_counter()
    for attempt in range(2):
        if not attempt and initial is not None:
            generation = {"response_text": initial}
        else:
            generation = await _generate_coach_response(
                body=body,
                history=history,
                diary_content=diary_content,
                context_block=context_block,
                system_prompt=system_prompt,
                prompt_config=prompt_config,
            )
        raw = str(generation["response_text"])
        visible = _visible(raw)
        _, control = coach_phase_service.extract_control_block(raw)
        violations = _safety(visible, raw_state, control)
        if not coach_response_lint.requires_regeneration(violations):
            if visible:
                break
            raise ValueError("Empty coach response")
        if emitted:
            # A replacement cannot retract already delivered sentences.
            visible, control = emitted, None
            break
        if attempt:
            raise ValueError("Unsafe coach response after retry")
        logger.info(
            "coach regeneration",
            extra={
                "first_attempt_ms": round((perf_counter() - attempt_started) * 1000),
                "rules": sorted({_rule_family(v) for v in violations}),
            },
        )
        context_block = context_service.join_context_blocks(
            [context_block, coach_response_lint.build_retry_context(violations)]
        )
    return {
        **generation,
        "visible_response_text": visible,
        "coach_control": control,
        "coach_lint_regenerated": bool(attempt),
        "coach_lint_violations": violations,
    }


async def _checked_sentences(parts, state):
    """Yield checked prefixes with their raw source, then a final raw snapshot."""
    raw = emitted = ""
    async for part in parts:
        raw += part
        visible = _visible(raw)
        offset = len(emitted)
        for end in re.finditer(r"[。！？!?]|\n", visible[offset:]):
            # Recompute against the stable slice start even after a yield.
            prefix = visible[: offset + end.end()].rstrip()
            if len(prefix) <= len(emitted):
                continue
            if coach_response_lint.requires_regeneration(_safety(prefix, state)):
                yield None, raw
                return
            emitted = prefix
            yield emitted, raw
    yield None, raw


async def _try_update_summary(
    *,
    session_doc,
    session_data: dict,
    messages: list[dict[str, str]],
    diary_context: str | None,
    prompt_config: dict,
    now: datetime,
) -> None:
    try:
        await context_service.maybe_update_session_summary(
            session_doc,
            session_data=session_data,
            messages=messages,
            diary_context=diary_context,
            config=prompt_config,
            now=now,
        )
    except Exception as exc:  # noqa: BLE001
        logger.warning("coach summary update failed: %s", exc)


async def _persist_fixed_coach_response(
    *,
    session_doc,
    session_data: dict,
    message: str,
    visible_response_text: str,
    coach_control: dict,
    prompt_version_id: str | None,
    user_now: datetime,
) -> None:
    """Persist a server-routed coach response that did not call a model."""
    messages_ref = session_doc.collection("messages")
    user_msg_id = str(uuid.uuid4())
    await messages_ref.document(user_msg_id).set(
        {
            "role": "user",
            "content": message,
            "metadata": None,
            "created_at": user_now,
        }
    )

    assistant_now = datetime.now(UTC)
    assistant_msg_id = str(uuid.uuid4())
    coach_state = coach_phase_service.apply_control_state(
        session_data.get("coach_state"),
        coach_control,
        now=assistant_now,
    )
    await messages_ref.document(assistant_msg_id).set(
        {
            "role": "assistant",
            "content": visible_response_text,
            "metadata": {
                "model": "server-boundary",
                "prompt_version_id": prompt_version_id,
                "coach_control": coach_control,
            },
            "created_at": assistant_now,
        }
    )

    base_message_count = int(session_data.get("message_count", 0) or 0)
    await session_doc.update(
        {
            "message_count": base_message_count + 2,
            "last_message_at": assistant_now,
            "updated_at": assistant_now,
            "coach_state": coach_state,
        }
    )


async def _maybe_create_triage_task(
    *,
    db: AsyncClient,
    user_id: str,
    session_id: str,
    session_data: dict,
    coach_control: dict[str, Any] | None,
    cycle_element: str | None,
    now: datetime,
) -> str | None:
    candidate = coach_phase_service.task_write_candidate(
        session_data.get("coach_state"),
        coach_control,
    )
    if not candidate:
        return None

    task_id = str(uuid.uuid4())
    task_data = {
        "user_id": user_id,
        "title": candidate["title"],
        "description": None,
        "status": "pending",
        "session_id": session_id,
        "cycle_element": cycle_element,
        "due_date": None,
        "completed_at": None,
        "source": "coach_triage",
        "created_at": now,
        "updated_at": now,
    }
    await tasks_ref(db).document(task_id).set(task_data)
    return task_id


@router.post("/coach/stream")
async def chat_stream(
    body: CoachRequest,
    user_id: str = Depends(get_current_user),
    db: AsyncClient = Depends(get_firestore),
):
    """Server-Sent Events で chunk 単位に応答を返す."""
    started = perf_counter()
    _validate_input_size(body.message)
    now = datetime.now(UTC)
    session_id, session_doc, session_data = await _ensure_session(
        db, user_id, body, now
    )
    effective_diary_content = await _remember_diary_context(
        session_doc,
        session_data,
        body.diary_content,
        now,
    )
    prompt_config, prompt_version_id = await prompt_service.get_active_config(db)
    boundary_route = coach_phase_service.detect_boundary_route(body.message)
    if boundary_route:
        visible_response_text = coach_phase_service.boundary_response(boundary_route)
        coach_control = coach_phase_service.boundary_control(
            session_data.get("coach_state"),
            boundary_route,
        )
        await _persist_fixed_coach_response(
            session_doc=session_doc,
            session_data=session_data,
            message=body.message,
            visible_response_text=visible_response_text,
            coach_control=coach_control,
            prompt_version_id=prompt_version_id,
            user_now=now,
        )

        async def fixed_event_source():
            yield f"event: session\ndata: {json.dumps({'session_id': session_id})}\n\n"
            yield f"data: {json.dumps({'chunk': visible_response_text})}\n\n"
            yield "event: done\ndata: {}\n\n"

        return StreamingResponse(fixed_event_source(), media_type="text/event-stream")

    messages_ref = session_doc.collection("messages")
    history, memory_context_block = await _load_context(
        db, messages_ref, user_id, session_id
    )
    prompt_config = coach_routing.route_config(
        prompt_config, body.message, history, session_data.get("coach_state")
    )
    model = _coach_model(prompt_config)
    phase_context_block = coach_phase_service.build_phase_context(
        session_data,
        config=prompt_config,
    )
    context_block = context_service.join_context_blocks(
        [memory_context_block, phase_context_block]
    )
    system_prompt = str(prompt_config["system_prompt"])

    estimate = ai_usage_service.estimate_coach_request(
        message=body.message,
        history=history,
        diary_content=effective_diary_content,
        context_block=context_block,
    )
    await ai_usage_service.reserve_monthly_budget(
        db,
        user_id=user_id,
        estimate=estimate,
    )

    # ユーザーメッセージは streaming 開始前に保存（途中で失敗しても残す）
    user_msg_id = str(uuid.uuid4())
    await messages_ref.document(user_msg_id).set(
        {"role": "user", "content": body.message, "metadata": None, "created_at": now}
    )

    async def event_source():
        # SSE 起動メッセージ
        yield f"event: session\ndata: {json.dumps({'session_id': session_id})}\n\n"
        generation_started = perf_counter()
        generation = None
        try:
            emitted = ""
            first_ms = None
            initial = None
            state = session_data.get("coach_state")
            async with asyncio.timeout(settings.coach_stream_timeout_seconds):
                if prompt_config.get(
                    "use_gemini_fallback", settings.use_gemini_fallback
                ) and not prompt_config.get("use_langgraph"):
                    parts = coach_service.chat_stream(
                        user_message=body.message,
                        history=history,
                        diary_content=effective_diary_content,
                        context_block=context_block,
                        system_prompt=system_prompt,
                        config=prompt_config,
                    )
                    async with aclosing(parts):
                        async for prefix, initial in _checked_sentences(parts, state):
                            if prefix is None:
                                break
                            delta = prefix[len(emitted) :]
                            emitted = prefix
                            if first_ms is None:
                                first_ms = round((perf_counter() - started) * 1000)
                            yield f"data: {json.dumps({'chunk': delta})}\n\n"
                generation = await _generate_linted_coach_response(
                    body=body,
                    history=history,
                    diary_content=effective_diary_content,
                    context_block=context_block,
                    system_prompt=system_prompt,
                    prompt_config=prompt_config,
                    raw_state=state,
                    initial=initial,
                    emitted=emitted,
                    attempt_started=generation_started,
                )
            visible_response_text = str(generation["visible_response_text"])[
                len(emitted) :
            ]
            ready = perf_counter()
            logger.info(
                "coach response ready",
                extra={
                    "first_chunk_ms": first_ms
                    if first_ms is not None
                    else round((ready - started) * 1000),
                    "model": model,
                    "prepare_ms": round((generation_started - started) * 1000),
                    "generate_and_check_ms": round((ready - generation_started) * 1000),
                    "ready_ms": round((ready - started) * 1000),
                    "regenerated": generation.get("coach_lint_regenerated"),
                },
            )
            if visible_response_text:
                yield f"data: {json.dumps({'chunk': visible_response_text})}\n\n"
        except TimeoutError:
            logger.warning("coach stream timeout", extra={"session_id": session_id})
            yield f"event: error\ndata: {json.dumps({'reason': 'timeout'})}\n\n"
        except Exception as exc:  # noqa: BLE001
            logger.exception("coach stream failed", extra={"session_id": session_id})
            yield (
                "event: error\ndata: "
                + json.dumps({"reason": "internal", "detail": str(exc)[:200]})
                + "\n\n"
            )
        finally:
            if generation:
                visible_response_text = str(generation["visible_response_text"])
                coach_control = generation.get("coach_control")
                coach_state = coach_phase_service.apply_control_state(
                    session_data.get("coach_state"),
                    coach_control,
                    now=datetime.now(UTC),
                )
                assistant_now = datetime.now(UTC)
                created_task_id = await _maybe_create_triage_task(
                    db=db,
                    user_id=user_id,
                    session_id=session_id,
                    session_data=session_data,
                    coach_control=coach_control,
                    cycle_element=body.context.cycle_element.value
                    if body.context and body.context.cycle_element
                    else None,
                    now=assistant_now,
                )
                if created_task_id:
                    candidate = coach_phase_service.task_write_candidate(
                        session_data.get("coach_state"),
                        coach_control,
                    )
                    if candidate:
                        coach_state = coach_phase_service.attach_task_to_state(
                            coach_state,
                            item_text=candidate["title"],
                            task_id=created_task_id,
                        )
                assistant_msg_id = str(uuid.uuid4())
                await messages_ref.document(assistant_msg_id).set(
                    {
                        "role": "assistant",
                        "content": visible_response_text,
                        "metadata": {
                            "model": model,
                            "streamed": True,
                            "prompt_version_id": prompt_version_id,
                            "coach_control": coach_control,
                            "created_task_id": created_task_id,
                            "coach_lint_regenerated": bool(
                                generation.get("coach_lint_regenerated")
                            ),
                            "coach_lint_violations": generation.get(
                                "coach_lint_violations"
                            ),
                        },
                        "created_at": assistant_now,
                    }
                )
                base_message_count = int(session_data.get("message_count", 0) or 0)
                next_message_count = base_message_count + 2
                await session_doc.update(
                    {
                        "message_count": next_message_count,
                        "last_message_at": assistant_now,
                        "updated_at": assistant_now,
                        "coach_state": coach_state,
                    }
                )
                summary_session_data = {
                    **session_data,
                    "message_count": next_message_count,
                }
                await _try_update_summary(
                    session_doc=session_doc,
                    session_data=summary_session_data,
                    messages=[
                        *history,
                        {"role": "user", "content": body.message},
                        {"role": "assistant", "content": visible_response_text},
                    ],
                    diary_context=effective_diary_content,
                    prompt_config=prompt_config,
                    now=assistant_now,
                )
            yield "event: done\ndata: {}\n\n"

    return StreamingResponse(event_source(), media_type="text/event-stream")


async def _with_timeout(agen, seconds: int):
    """async generator に総時間タイムアウトをかける."""
    queue: asyncio.Queue = asyncio.Queue()
    sentinel = object()

    async def pump():
        try:
            async for item in agen:
                await queue.put(item)
        finally:
            await queue.put(sentinel)

    task = asyncio.create_task(pump())
    try:
        async with asyncio.timeout(seconds):
            while True:
                item = await queue.get()
                if item is sentinel:
                    return
                yield item
    finally:
        if not task.done():
            task.cancel()
