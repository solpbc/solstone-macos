// SPDX-License-Identifier: AGPL-3.0-only
// Copyright (c) 2026 sol pbc

use super::*;
const AT: &str = "2026-08-04T12:00:00Z";

fn codex() -> Vec<Value> {
    vec![
        json!({"type":"session_meta","payload":{"id":"one","source":"cli","thread_source":"user"}}),
        json!({"type":"response_item","payload":{"role":"assistant","type":"message","phase":"final_answer","content":[{"type":"output_text","text":"first answer"}]}}),
        json!({"type":"response_item","payload":{"role":"assistant","type":"message","phase":"commentary","content":[{"type":"output_text","text":"private"}]}}),
        json!({"type":"response_item","timestamp":AT,"payload":{"role":"user","type":"message","content":[{"type":"input_text","text":"injected"},{"type":"input_text","text":"continue"}],"internal_chat_message_metadata_passthrough":{"content_item_kinds":["environment","user.text"]}}}),
        json!({"type":"event_msg","timestamp":AT,"payload":{"type":"user_message","message":"continue"}}),
    ]
}
fn lines(records: &[Value]) -> String {
    records.iter().map(|v| format!("{v}\n")).collect()
}
#[test]
fn typed_parts_only_with_one_preceding_answer() {
    let mut rows = codex();
    let mut copy = rows[3].clone();
    copy["metadata"] = json!({"inherited_user_message":true});
    rows.push(copy);
    rows.push(rows[3].clone());
    let turns = reader::read(lines(&rows).as_bytes(), Codex, None).unwrap();
    assert_eq!(turns.len(), 2);
    assert_eq!(turns[0].input, "continue");
    assert_eq!(turns[0].reply.as_deref(), Some("first answer"));
    assert!(turns[1].reply.is_none());
    assert_ne!(turns[0].id, turns[1].id);
    for source in ["exec", "mcp", "subagent", "custom"] {
        rows[0]["payload"]["source"] = json!(source);
        assert!(
            reader::read(lines(&rows).as_bytes(), Codex, None)
                .unwrap()
                .is_empty()
        );
    }
}
#[test]
fn claude_follows_parents_and_ignores_tools_and_automated_sessions() {
    let mut rows = vec![
        json!({"type":"assistant","entrypoint":"cli","uuid":"a","message":{"content":[{"type":"text","text":"answer"},{"type":"thinking","text":"private"}]}}),
        json!({"type":"user","uuid":"b","parentUuid":"a","message":{"content":[{"type":"tool_result","text":"private"}]}}),
        json!({"type":"user","uuid":"c","parentUuid":"b","isCompactSummary":true,"message":{"content":"private"}}),
        json!({"type":"assistant","uuid":"other","message":{"content":"wrong branch"}}),
        json!({"type":"user","uuid":"u","parentUuid":"c","origin":{"kind":"human"},"sessionId":"12345678-1234-1234-1234-123456789abc","timestamp":AT,"message":{"content":"my literal /path"}}),
    ];
    let turns = reader::read(lines(&rows).as_bytes(), ClaudeCode, None).unwrap();
    assert_eq!(turns.len(), 1);
    assert_eq!(turns[0].input, "my literal /path");
    assert_eq!(turns[0].reply.as_deref(), Some("answer"));
    rows[0]["entrypoint"] = json!("sdk-cli");
    assert!(
        reader::read(lines(&rows).as_bytes(), ClaudeCode, None)
            .unwrap()
            .is_empty()
    );
}
#[test]
fn compressed_resume_and_restart_retain_exact_batch() {
    let tmp = tempfile::tempdir().unwrap();
    let dir = tmp.path();
    let logs = dir.join("sessions");
    folder(&logs).unwrap();
    let bytes = lines(&codex());
    let path =
        logs.join("rollout-2026-08-04T12-00-00-01234567-0123-4567-89ab-0123456789ab.jsonl.zst");
    fs::write(&path, zstd::encode_all(bytes.as_bytes(), 1).unwrap()).unwrap();
    let mut state = State {
        once: Some("c".repeat(64)),
        through: i64::MAX,
        snapshot: BTreeMap::from([(
            snapshot_key(&path),
            (fs::metadata(&path).unwrap().len(), compressed(&path)),
        )]),
        ..State::default()
    };
    scan(dir, dir, Codex, &mut state, 0).unwrap();
    let item = pending(dir, Codex, false).unwrap().pop().unwrap();
    let mut value: Value = serde_json::from_slice(&fs::read(&item.path).unwrap()).unwrap();
    value["turns"][0]["id"] = json!("a".repeat(64));
    value["turns"][0]["thread"] = json!("b".repeat(64));
    assert_eq!(
        value,
        serde_json::from_str::<Value>(include_str!("agent-session.json")).unwrap()
    );
    save(&dir.join("state"), &serde_json::to_vec(&state).unwrap()).unwrap();
    fs::remove_file(path).unwrap();
    let file = logs.join("rollout-2026-08-04T12-00-00-01234567-0123-4567-89ab-0123456789ab.jsonl");
    fs::write(&file, format!("{bytes}{{")).unwrap();
    let mut state = load(&dir.join("state")).unwrap();
    scan(dir, dir, Codex, &mut state, 0).unwrap();
    assert_eq!(pending(dir, Codex, false).unwrap().len(), 1);
    fs::write(&file, format!("{bytes}{}\n", codex()[3])).unwrap();
    scan(dir, dir, Codex, &mut state, 0).unwrap();
    assert_eq!(state.seen.len(), 2);
    assert_eq!(pending(dir, Codex, false).unwrap().len(), 2);
    assert!(!scan(dir, dir, Codex, &mut state, 0).unwrap());
}
#[test]
fn old_history_then_transcript_then_expiry() {
    let tmp = tempfile::tempdir().unwrap();
    let dir = tmp.path();
    let logs = dir.join("projects/p");
    folder(&logs).unwrap();
    let now = Timestamp::now().as_millisecond();
    fs::write(
        dir.join("history.jsonl"),
        lines(&[
            json!({"timestamp":100000,"sessionId":"12345678-1234-1234-1234-123456789abc","display":"typed"}),
            json!({"timestamp":now,"sessionId":"new","display":"recent"}),
        ]),
    )
    .unwrap();
    let mut state = State::default();
    scan(dir, dir, ClaudeCode, &mut state, now).unwrap();
    let path = logs.join("12345678-1234-1234-1234-123456789abc.jsonl");
    fs::write(&path,lines(&[json!({"type":"user","entrypoint":"cli","uuid":"u","origin":{"kind":"human"},"sessionId":"12345678-1234-1234-1234-123456789abc","timestamp":AT,"message":{"content":"typed"}})])).unwrap();
    scan(dir, dir, ClaudeCode, &mut state, now).unwrap();
    fs::remove_file(path).unwrap();
    scan(dir, dir, ClaudeCode, &mut state, now + 86400000).unwrap();
    assert_eq!(pending(dir, ClaudeCode, false).unwrap().len(), 1);
}

#[test]
fn import_boundary_survives_restart_and_bad_neighbor() {
    let tmp = tempfile::tempdir().unwrap();
    let dir = tmp.path();
    let logs = dir.join("sessions");
    folder(&logs).unwrap();
    let file = logs.join("rollout-2026-08-04T12-00-00-01234567-0123-4567-89ab-0123456789ab.jsonl");
    let bad = logs.join("rollout-2026-08-04T12-00-01-01234567-0123-4567-89ab-0123456789ac.jsonl");
    let text = lines(&codex());
    fs::write(&file, &text).unwrap();
    fs::write(&bad, "not json\n").unwrap();
    let mut state = State {
        once: Some("c".repeat(64)),
        through: i64::MAX,
        snapshot: discover(dir, Codex, false)
            .unwrap()
            .iter()
            .map(|p| {
                (
                    snapshot_key(p),
                    (fs::metadata(p).unwrap().len(), compressed(p)),
                )
            })
            .collect(),
        ..State::default()
    };
    fs::write(&file, format!("{text}{}\n", codex()[3])).unwrap();
    fs::write(
        logs.join("rollout-2026-08-04T12-00-02-01234567-0123-4567-89ab-0123456789ae.jsonl"),
        text.replace("one", "two"),
    )
    .unwrap();
    save(&dir.join("state"), &serde_json::to_vec(&state).unwrap()).unwrap();
    state = load(&dir.join("state")).unwrap();
    scan(dir, dir, Codex, &mut state, 0).unwrap();
    assert!(state.error && state.once.is_none());
    assert_eq!(state.seen.len(), 1);
    fs::remove_file(bad).unwrap();
    state.enabled = true;
    scan(dir, dir, Codex, &mut state, 0).unwrap();
    assert_eq!(state.seen.len(), 3);
}
#[test]
fn segmented_resume_reloads_predecessor_but_not_another_threads_reply() {
    let tmp = tempfile::tempdir().unwrap();
    let dir = tmp.path();
    let logs = dir.join("sessions");
    folder(&logs).unwrap();
    let file =
        logs.join("rollout-2026-08-04T12-00-00-01234567-0123-4567-89ab-0123456789ab.jsonl.zst");
    let bytes = lines(&codex()[..3]);
    fs::write(&file, zstd::encode_all(bytes.as_bytes(), 1).unwrap()).unwrap();
    let mut state = State::default();
    scan(dir, dir, Codex, &mut state, 0).unwrap();
    let mut records = codex();
    records.drain(1..3);
    fs::write(logs.join("rollout-2026-08-04T12-00-01-01234567-0123-4567-89ab-0123456789ab_01234567-0123-4567-89ab-0123456789aa.jsonl"),lines(&records)).unwrap();
    scan(dir, dir, Codex, &mut state, 0).unwrap();
    let item = pending(dir, Codex, false).unwrap().pop().unwrap();
    let value: Value = serde_json::from_slice(&fs::read(item.path).unwrap()).unwrap();
    assert_eq!(value["turns"][0]["reply"], "first answer");
    let mut thread = reader::Codex::default();
    reader::read_part(bytes.as_bytes(), Codex, None, &mut thread).unwrap();
    records[0]["payload"]["id"] = json!("fork");
    let fork = reader::read_part(lines(&records).as_bytes(), Codex, None, &mut thread).unwrap();
    assert!(fork[0].reply.is_none());
}
#[test]
fn event_order_does_not_choose_identity_or_merge_different_turns() {
    let mut rows = codex();
    rows[3]["payload"]["id"] = json!("canonical");
    for event in [
        rows[4].clone(),
        json!({"timestamp":AT,"type":"event_msg","payload":{"type":"item_completed","item":{"type":"UserMessage","id":"local","content":[{"type":"text","text":"continue"}]}}}),
    ] {
        rows[4] = event;
        let a = reader::read(lines(&rows).as_bytes(), Codex, None).unwrap();
        assert_eq!(a.len(), 1);
        rows.swap(3, 4);
        let b = reader::read(lines(&rows).as_bytes(), Codex, None).unwrap();
        assert_eq!(
            serde_json::to_value(a).unwrap(),
            serde_json::to_value(b).unwrap()
        );
        rows.swap(3, 4);
    }
    rows[3]["turn_id"] = json!("t1");
    rows[4]["turn_id"] = json!("t2");
    assert_eq!(
        reader::read(lines(&rows).as_bytes(), Codex, None)
            .unwrap()
            .len(),
        2
    );
}
#[test]
fn sdk_continuation_cannot_supply_context() {
    let rows = [
        json!({"type":"assistant","entrypoint":"cli","uuid":"a","message":{"content":"earlier"}}),
        json!({"type":"assistant","entrypoint":"sdk-cli","parentUuid":"a","uuid":"b","message":{"content":"automatic"}}),
        json!({"type":"user","entrypoint":"cli","parentUuid":"b","uuid":"c","sessionId":"one","timestamp":AT,"origin":{"kind":"human"},"message":{"content":"hello"}}),
    ];
    let turns = reader::read(lines(&rows).as_bytes(), ClaudeCode, None).unwrap();
    assert!(turns[0].reply.is_none());
}

#[test]
fn controls_hold_pending_and_reset_only_on_new_pairing() {
    let tmp = tempfile::tempdir().unwrap();
    let root = tmp.path();
    let logs = root.join("codex/sessions");
    folder(&logs).unwrap();
    let call = |op: &str, name: &str, token: &str| {
        dispatch_at(root, op, name, token, |agent| Ok(root.join(agent.name()))).unwrap()
    };
    let file = logs.join("rollout-2026-08-04T12-00-00-01234567-0123-4567-89ab-0123456789ab.jsonl");
    fs::write(&file, "").unwrap();
    fs::write(logs.join("rollout-unrelated.jsonl"), "junk").unwrap();
    assert_eq!(call("status", "", "")["codex"]["detected"], false);
    let input = lines(&codex());
    fs::write(&file, &input).unwrap();
    assert_eq!(call("status", "", "")["codex"]["detected"], true);
    call("on", "codex", "");
    assert_eq!(call("scan", "", "one")["codex"]["pending"], 1);
    let next = call("next", "", "");
    let token = next["token"].as_str().unwrap();
    assert_eq!(call("next", "", "")["token"], token);
    call("trouble", "codex", "");
    assert_eq!(call("ready", "codex", ""), false);
    assert!(call("next", "", "").is_null());
    assert_eq!(call("scan", "", "one")["codex"]["error"], true);
    assert_eq!(call("ready", "codex", ""), true);
    call("ack", "codex", token);
    assert_eq!(call("status", "", "")["codex"]["error"], false);
    assert_eq!(call("scan", "", "one")["codex"]["pending"], 0);
    fs::write(&file, format!("{input}{}\n", codex()[3])).unwrap();
    assert_eq!(call("scan", "", "one")["codex"]["pending"], 1);
    assert_eq!(call("off", "codex", "")["codex"]["pending"], 0);
    assert!(call("next", "", "").is_null());
    call("on", "codex", "");
    assert_eq!(call("scan", "", "two")["codex"]["pending"], 2);
    while let Some(t) = call("next", "", "")["token"].as_str() {
        call("ack", "codex", t);
    }
    assert_eq!(call("scan", "", "two")["codex"]["pending"], 0);
}
#[test]
fn failed_transcript_does_not_suppress_history_after_expiry() {
    let tmp = tempfile::tempdir().unwrap();
    let root = tmp.path();
    let project = root.join("projects/proj");
    folder(&project).unwrap();
    let id = "01234567-0123-4567-89ab-0123456789ab";
    let log = project.join(format!("{id}.jsonl"));
    fs::write(&log, "{bad}\n").unwrap();
    fs::write(
        root.join("history.jsonl"),
        lines(&[json!({"timestamp":1000,"display":"typed","sessionId":id})]),
    )
    .unwrap();
    let mut state = State::default();
    let now = Timestamp::now().as_millisecond();
    scan(root, root, ClaudeCode, &mut state, now).unwrap();
    assert!(state.error && state.seen.is_empty() && state.covered.is_empty());
    fs::remove_file(log).unwrap();
    scan(root, root, ClaudeCode, &mut state, now).unwrap();
    assert_eq!(state.seen.len(), 1);
}

#[test]
fn enabled_root_survives_daemon_environment_and_late_typed_twin() {
    let temp = tempfile::tempdir().unwrap();
    let base = temp.path();
    let cli = base.join("local");
    let dir = cli.join("sessions");
    folder(&dir).unwrap();
    let filename = "rollout-2026-08-04T12-00-00-01234567-0123-4567-89ab-0123456789ab.jsonl";
    let file = dir.join(filename);
    let mut rows = codex();
    let mut typed = rows.remove(3);
    typed["payload"]["id"] = json!("assigned-later");
    fs::write(&file, lines(&rows)).unwrap();
    dispatch_at(base, "once", "codex", "", |_| Ok(cli.clone())).unwrap();
    let archive = cli.join("archived_sessions");
    folder(&archive).unwrap();
    let zst = archive.join(format!("{filename}.zst"));
    fs::write(&zst, zstd::encode_all(lines(&rows).as_bytes(), 1).unwrap()).unwrap();
    fs::remove_file(&file).unwrap();
    let daemon = |op: &str, name: &str, token: &str| {
        dispatch_at(base, op, name, token, |_| Ok(base.join("other"))).unwrap()
    };
    assert_eq!(daemon("scan", "", "pair")["codex"]["pending"], 1);
    daemon(
        "ack",
        "codex",
        daemon("next", "", "")["token"].as_str().unwrap(),
    );
    dispatch_at(base, "on", "codex", "", |_| Ok(cli.clone())).unwrap();
    rows.push(typed);
    fs::write(&file, lines(&rows)).unwrap();
    fs::remove_file(&zst).unwrap();
    assert_eq!(daemon("scan", "", "pair")["codex"]["pending"], 0);
    rows.push(codex()[3].clone());
    fs::write(&file, lines(&rows)).unwrap();
    assert_eq!(daemon("scan", "", "pair")["codex"]["pending"], 1);
}

#[test]
fn segmented_event_twin_is_delivered_once_even_after_ack() {
    for ack in [false, true] {
        let tmp = tempfile::tempdir().unwrap();
        let base = tmp.path();
        let logs = base.join("sessions");
        folder(&logs).unwrap();
        let first =
            logs.join("rollout-2026-08-04T12-00-00-01234567-0123-4567-89ab-0123456789ab.jsonl.zst");
        let second=logs.join("rollout-2026-08-04T12-00-01-01234567-0123-4567-89ab-0123456789ab_01234567-0123-4567-89ab-0123456789aa.jsonl");
        let mut rows = codex();
        let mut typed = rows.remove(3);
        typed["payload"]["id"] = json!("typed");
        fs::write(
            &first,
            zstd::encode_all(lines(&rows).as_bytes(), 1).unwrap(),
        )
        .unwrap();
        let mut state = State::default();
        if ack {
            scan(base, base, Codex, &mut state, 0).unwrap();
            fs::remove_file(&pending(base, Codex, false).unwrap()[0].path).unwrap();
        }
        fs::write(second, lines(&[rows[0].clone(), typed])).unwrap();
        scan(base, base, Codex, &mut state, 0).unwrap();
        let count: usize = pending(base, Codex, false)
            .unwrap()
            .iter()
            .map(|d| {
                serde_json::from_slice::<Value>(&fs::read(&d.path).unwrap()).unwrap()["turns"]
                    .as_array()
                    .unwrap()
                    .len()
            })
            .sum();
        assert_eq!(count, usize::from(!ack));
    }
}
#[test]
fn sync_revisits_materialized_snapshot_with_later_turn() {
    let tmp = tempfile::tempdir().unwrap();
    let base = tmp.path();
    let logs = base.join("sessions");
    folder(&logs).unwrap();
    let first =
        logs.join("rollout-2026-08-04T12-00-00-01234567-0123-4567-89ab-0123456789ab.jsonl.zst");
    let mut rows = codex();
    fs::write(
        &first,
        zstd::encode_all(lines(&rows).as_bytes(), 1).unwrap(),
    )
    .unwrap();
    let mut state = State {
        once: Some("a".repeat(64)),
        through: AT.parse::<Timestamp>().unwrap().as_millisecond(),
        snapshot: BTreeMap::from([(
            snapshot_key(&first),
            (fs::metadata(&first).unwrap().len(), true),
        )]),
        ..Default::default()
    };
    let mut later = rows[3].clone();
    later["timestamp"] = json!("2026-08-04T12:15:00Z");
    rows.push(later);
    fs::write(first.with_extension(""), lines(&rows)).unwrap();
    fs::remove_file(first).unwrap();
    scan(base, base, Codex, &mut state, 0).unwrap();
    assert_eq!(state.seen.len(), 1);
    state.enabled = true;
    scan(base, base, Codex, &mut state, 0).unwrap();
    assert_eq!(state.seen.len(), 2);
}

#[test]
fn slow_failed_group_yields_to_the_next_rollout() {
    let tmp = tempfile::tempdir().unwrap();
    let base = tmp.path();
    let logs = base.join("sessions");
    folder(&logs).unwrap();
    fs::write(
        logs.join("rollout-2026-08-04T12-00-00-01234567-0123-4567-89ab-0123456789aa.jsonl"),
        "bad\n",
    )
    .unwrap();
    fs::write(
        logs.join("rollout-2026-08-04T12-00-01-01234567-0123-4567-89ab-0123456789ab.jsonl"),
        lines(&codex()),
    )
    .unwrap();
    let mut state = State::default();
    scan_with_budget(base, base, Codex, &mut state, 0, 0).unwrap();
    assert!(state.error && state.more);
    scan_with_budget(base, base, Codex, &mut state, 0, 0).unwrap();
    assert!(state.error && !state.more);
    assert_eq!(pending(base, Codex, false).unwrap().len(), 1);
}
