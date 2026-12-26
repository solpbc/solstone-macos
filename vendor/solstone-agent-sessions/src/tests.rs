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
    scan(dir, dir, Codex, &mut state, 0, false).unwrap();
    let item = pending(dir, Codex, false, false).unwrap().pop().unwrap();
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
    scan(dir, dir, Codex, &mut state, 0, false).unwrap();
    assert_eq!(pending(dir, Codex, false, false).unwrap().len(), 1);
    fs::write(&file, format!("{bytes}{}\n", codex()[3])).unwrap();
    scan(dir, dir, Codex, &mut state, 0, false).unwrap();
    assert_eq!(state.seen.len(), 2);
    assert_eq!(pending(dir, Codex, false, false).unwrap().len(), 2);
    assert!(!scan(dir, dir, Codex, &mut state, 0, false).unwrap());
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
    scan(dir, dir, ClaudeCode, &mut state, now, false).unwrap();
    let path = logs.join("12345678-1234-1234-1234-123456789abc.jsonl");
    fs::write(&path,lines(&[json!({"type":"user","entrypoint":"cli","uuid":"u","origin":{"kind":"human"},"sessionId":"12345678-1234-1234-1234-123456789abc","timestamp":AT,"message":{"content":"typed"}})])).unwrap();
    scan(dir, dir, ClaudeCode, &mut state, now, false).unwrap();
    fs::remove_file(path).unwrap();
    scan(dir, dir, ClaudeCode, &mut state, now + 86400000, false).unwrap();
    assert_eq!(pending(dir, ClaudeCode, false, false).unwrap().len(), 1);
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
    scan(dir, dir, Codex, &mut state, 0, false).unwrap();
    assert!(state.error && state.once.is_none());
    assert_eq!(state.seen.len(), 1);
    fs::remove_file(bad).unwrap();
    state.enabled = true;
    scan(dir, dir, Codex, &mut state, 0, false).unwrap();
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
    scan(dir, dir, Codex, &mut state, 0, false).unwrap();
    let mut records = codex();
    records.drain(1..3);
    fs::write(logs.join("rollout-2026-08-04T12-00-01-01234567-0123-4567-89ab-0123456789ab_01234567-0123-4567-89ab-0123456789aa.jsonl"),lines(&records)).unwrap();
    scan(dir, dir, Codex, &mut state, 0, false).unwrap();
    let item = pending(dir, Codex, false, false).unwrap().pop().unwrap();
    let value: Value = serde_json::from_slice(&fs::read(item.path).unwrap()).unwrap();
    assert_eq!(value["turns"][0]["reply"], "first answer");
    let mut thread = reader::Codex::default();
    reader::read_part(bytes.as_bytes(), Codex, None, &mut thread).unwrap();
    records[0]["payload"]["id"] = json!("fork");
    let fork = reader::read_part(lines(&records).as_bytes(), Codex, None, &mut thread)
        .unwrap()
        .0;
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
    scan(root, root, ClaudeCode, &mut state, now, false).unwrap();
    assert!(state.error && state.seen.is_empty() && state.covered.is_empty());
    fs::remove_file(log).unwrap();
    scan(root, root, ClaudeCode, &mut state, now, false).unwrap();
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
    assert_eq!(daemon("scan", CAPABILITY, "pair")["codex"]["pending"], 1);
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
            scan(base, base, Codex, &mut state, 0, false).unwrap();
            fs::remove_file(&pending(base, Codex, false, false).unwrap()[0].path).unwrap();
        }
        fs::write(second, lines(&[rows[0].clone(), typed])).unwrap();
        scan(base, base, Codex, &mut state, 0, false).unwrap();
        let count: usize = pending(base, Codex, false, false)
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
    rows.push(json!({"type":"event_msg","timestamp":AT,"payload":{"type":"agent_message","message":"original answer"}}));
    fs::write(
        &first,
        zstd::encode_all(lines(&rows).as_bytes(), 1).unwrap(),
    )
    .unwrap();
    let mut state = State {
        once: Some("a".repeat(64)),
        recent: Some(HashSet::new()),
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
    scan(base, base, Codex, &mut state, 0, true).unwrap();
    let turns = staged_for(base, Codex);
    assert_eq!(turns.len(), 2);
    let last = turns.iter().find(|row| row["input"] == "").unwrap();
    assert_eq!(last["reply"], "original answer");
    assert_eq!(last["ms"], state.through);
    state.enabled = true;
    scan(base, base, Codex, &mut state, 0, true).unwrap();
    let resumed = staged_for(base, Codex);
    assert_eq!(resumed.len(), 3);
    assert_eq!(
        resumed
            .iter()
            .filter(|row| row["reply"] == "original answer")
            .count(),
        1
    );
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
    scan_with_budget(base, base, Codex, &mut state, 0, false, 0).unwrap();
    assert!(state.error && state.more);
    scan_with_budget(base, base, Codex, &mut state, 0, false, 0).unwrap();
    assert!(state.error && !state.more);
    assert_eq!(pending(base, Codex, false, false).unwrap().len(), 1);
}

const SESSION: &str = "12345678-1234-1234-1234-123456789abc";
fn claude_session(times: [&str; 3]) -> Vec<Value> {
    let row = |v: Value| {
        let mut v = v;
        v["sessionId"] = json!(SESSION);
        v
    };
    vec![
        row(
            json!({"type":"user","entrypoint":"cli","uuid":"u1","origin":{"kind":"human"},"timestamp":times[0],"message":{"content":"Why did the build fail?"}}),
        ),
        row(
            json!({"type":"assistant","uuid":"a1","parentUuid":"u1","timestamp":times[1],"message":{"id":"m1","content":[{"type":"text","text":"Let me look at the timer code"}]}}),
        ),
        row(
            json!({"type":"assistant","uuid":"a2","parentUuid":"a1","timestamp":times[1],"message":{"id":"m1","content":[{"type":"tool_use","name":"Bash"}]}}),
        ),
        row(
            json!({"type":"user","uuid":"t1","parentUuid":"a2","timestamp":times[1],"toolUseResult":{},"message":{"content":[{"type":"tool_result","text":"private"}]}}),
        ),
        row(
            json!({"type":"assistant","uuid":"a3","parentUuid":"t1","timestamp":times[2],"message":{"id":"m2","content":[{"type":"text","text":"The last unit fails: beep.h is missing."}]}}),
        ),
        row(json!({"type":"system","uuid":"s1","parentUuid":"a3","timestamp":times[2]})),
    ]
}
fn thanks(at: &str) -> Value {
    json!({"type":"user","uuid":"u2","parentUuid":"s1","origin":{"kind":"human"},"sessionId":SESSION,"timestamp":at,"message":{"content":"thanks"}})
}
fn staged(dir: &Path) -> Vec<Value> {
    staged_for(dir, ClaudeCode)
}
fn staged_for(dir: &Path, agent: Agent) -> Vec<Value> {
    let mut found: Vec<_> = [dir.to_owned(), dir.join("final")]
        .iter()
        .filter(|d| d.exists())
        .flat_map(|d| pending_in(d, agent, false).unwrap())
        .collect();
    found.sort_by(|a, b| a.token.cmp(&b.token));
    found
        .into_iter()
        .flat_map(|d| {
            let v: Value = serde_json::from_slice(&fs::read(d.path).unwrap()).unwrap();
            v["turns"].as_array().unwrap().clone()
        })
        .collect()
}
#[test]
fn a_sessions_last_text_reply_is_its_final_and_a_later_prompt_takes_it() {
    let mut rows = claude_session([AT, AT, "2026-08-04T12:01:00Z"]);
    let (turns, last) = reader::read_part(
        lines(&rows).as_bytes(),
        ClaudeCode,
        None,
        &mut reader::Codex::default(),
    )
    .unwrap();
    assert_eq!(turns.len(), 1);
    assert!(turns[0].reply.is_none());
    let last = last.unwrap();
    assert_eq!(last.input, "");
    assert_eq!(
        last.reply.as_deref(),
        Some("The last unit fails: beep.h is missing.")
    );
    assert_eq!(last.ms, 1785844860000);
    assert_eq!(last.context.as_ref(), Some(&last.id));
    rows.push(thanks("2026-08-04T12:02:00Z"));
    let (turns, none) = reader::read_part(
        lines(&rows).as_bytes(),
        ClaudeCode,
        None,
        &mut reader::Codex::default(),
    )
    .unwrap();
    assert!(none.is_none());
    assert_eq!(turns[1].reply, last.reply);
    assert_eq!(turns[1].context, last.context);
}
#[test]
fn final_reply_waits_for_quiet_and_a_journal_that_takes_it() {
    let tmp = tempfile::tempdir().unwrap();
    let dir = tmp.path();
    let logs = dir.join("projects/p");
    folder(&logs).unwrap();
    let path = logs.join(format!("{SESSION}.jsonl"));
    let mut rows = claude_session([AT, AT, "2026-08-04T12:01:00Z"]);
    fs::write(&path, lines(&rows)).unwrap();
    let still = fs::metadata(&path)
        .unwrap()
        .modified()
        .unwrap()
        .duration_since(SystemTime::UNIX_EPOCH)
        .unwrap()
        .as_millis() as i64;
    let mut state = State {
        enabled: true,
        ..State::default()
    };
    // A journal without the capability: only the prompt.
    scan(dir, dir, ClaudeCode, &mut state, still + QUIET_MS, false).unwrap();
    assert_eq!(staged(dir).len(), 1);
    assert!(!dir.join("final").exists());
    // Still being written: held until quiet, without a file change.
    state.files.clear();
    scan(dir, dir, ClaudeCode, &mut state, still + 1000, true).unwrap();
    assert!(!dir.join("final").exists());
    assert_eq!(state.due.values().next(), Some(&(still + QUIET_MS)));
    assert!(!scan(dir, dir, ClaudeCode, &mut state, still + 2000, true).unwrap());
    scan(dir, dir, ClaudeCode, &mut state, still + QUIET_MS, true).unwrap();
    assert!(state.due.is_empty());
    let turns = staged(dir);
    assert_eq!(turns.len(), 2);
    let last = turns.iter().find(|t| t["input"] == "").unwrap();
    assert_eq!(last["reply"], "The last unit fails: beep.h is missing.");
    // The journal ingests these same bytes.
    let file = &pending_in(&dir.join("final"), ClaudeCode, false).unwrap()[0].path;
    let mut batch: Value = serde_json::from_slice(&fs::read(file).unwrap()).unwrap();
    batch["turns"][0]["id"] = json!("a".repeat(64));
    batch["turns"][0]["thread"] = json!("b".repeat(64));
    assert_eq!(
        batch,
        serde_json::from_str::<Value>(include_str!("agent-session-final.json")).unwrap()
    );
    assert!(pending(dir, ClaudeCode, false, false).unwrap().len() == 1);
    assert!(pending(dir, ClaudeCode, false, true).unwrap().len() == 2);
    // Sent once.
    state.files.clear();
    scan(dir, dir, ClaudeCode, &mut state, still + QUIET_MS, true).unwrap();
    assert_eq!(staged(dir).len(), 2);
    // Resumed: the next prompt does not carry the reply again.
    rows.push(thanks("2026-08-04T12:02:00Z"));
    fs::write(&path, lines(&rows)).unwrap();
    scan(dir, dir, ClaudeCode, &mut state, still + QUIET_MS, true).unwrap();
    let turns = staged(dir);
    assert_eq!(turns.len(), 3);
    let resumed = turns.iter().find(|t| t["input"] == "thanks").unwrap();
    assert!(resumed.get("reply").is_none());
}
#[test]
fn a_new_pairing_holds_final_replies_until_its_journal_takes_them() {
    let tmp = tempfile::tempdir().unwrap();
    let root = tmp.path();
    let logs = root.join("claude_code/projects/p");
    folder(&logs).unwrap();
    let call = |op: &str, name: &str, token: &str| {
        dispatch_at(root, op, name, token, |agent| Ok(root.join(agent.name()))).unwrap()
    };
    let path = logs.join(format!("{SESSION}.jsonl"));
    fs::write(
        &path,
        lines(&claude_session([AT, AT, "2026-08-04T12:01:00Z"])),
    )
    .unwrap();
    File::options()
        .write(true)
        .open(&path)
        .unwrap()
        .set_modified(SystemTime::now() - std::time::Duration::from_secs(3600))
        .unwrap();
    call("on", "claude_code", "");
    let status = call("scan", "", "one");
    assert_eq!(status["finals"], false);
    assert_eq!(status["claude_code"]["pending"], 1);
    let token = call("next", "", "")["token"].as_str().unwrap().to_owned();
    call("ack", "claude_code", &token);
    call("finals", "", "one");
    let state = || load(&root.join("agent-sessions/claude_code/state.json")).unwrap();
    assert!(state().files.is_empty());
    assert_eq!(call("scan", "", "one")["claude_code"]["pending"], 1);
    // Asked again: nothing is cleared or resent.
    call("finals", "", "one");
    assert!(!state().files.is_empty());
    assert_eq!(call("scan", "", "one")["claude_code"]["pending"], 1);
    // Withdrawn on the same pairing: held, while typed turns still go.
    call("finals", "", "");
    let path2 = logs.join("22345678-1234-1234-1234-123456789abc.jsonl");
    fs::write(&path2, lines(&[json!({"type":"user","entrypoint":"cli","uuid":"x","origin":{"kind":"human"},"sessionId":"22345678-1234-1234-1234-123456789abc","timestamp":AT,"message":{"content":"other"}})])).unwrap();
    assert_eq!(call("scan", "", "one")["claude_code"]["pending"], 1);
    let token = call("next", "", "")["token"].as_str().unwrap().to_owned();
    call("ack", "claude_code", &token);
    assert!(call("next", "", "").is_null());
    call("finals", "", "one");
    // A new pairing: the reply waits, held, for a journal that takes it.
    let status = call("scan", "", "two");
    assert_eq!(status["finals"], false);
    assert_eq!(status["claude_code"]["pending"], 1);
    assert_eq!(
        pending(
            &root.join("agent-sessions/claude_code"),
            ClaudeCode,
            false,
            true
        )
        .unwrap()
        .len(),
        2
    );
    call("finals", "", "two");
    // Like every turn after a new pairing, it may be offered again; the
    // journal keeps one copy by its id.
    for _ in 0..2 {
        while let Some(t) = call("next", "", "")["token"].as_str() {
            call("ack", "claude_code", t);
        }
        call("scan", "", "two");
    }
    assert_eq!(call("scan", "", "two")["claude_code"]["pending"], 0);
}
#[test]
fn codex_final_answer_is_sent_once_and_not_repeated() {
    let tmp = tempfile::tempdir().unwrap();
    let dir = tmp.path();
    let logs = dir.join("sessions");
    folder(&logs).unwrap();
    let path = logs.join("rollout-2026-08-04T12-00-00-01234567-0123-4567-89ab-0123456789ab.jsonl");
    let mut rows = codex();
    rows.push(json!({"type":"response_item","timestamp":"2026-08-04T12:01:00Z","payload":{"role":"assistant","type":"message","phase":"commentary","content":[{"type":"output_text","text":"working"}]}}));
    rows.push(json!({"type":"response_item","timestamp":"2026-08-04T12:02:00Z","payload":{"role":"assistant","type":"message","phase":"final_answer","content":[{"type":"output_text","text":"done"}]}}));
    fs::write(&path, lines(&rows)).unwrap();
    let mut state = State {
        enabled: true,
        ..State::default()
    };
    scan(dir, dir, Codex, &mut state, i64::MAX / 2, true).unwrap();
    let last = pending_in(&dir.join("final"), Codex, false).unwrap();
    assert_eq!(last.len(), 1);
    let v: Value = serde_json::from_slice(&fs::read(&last[0].path).unwrap()).unwrap();
    assert_eq!(v["turns"][0]["reply"], "done");
    assert_eq!(v["turns"][0]["ms"], 1785844920000i64);
    rows.push(json!({"type":"event_msg","timestamp":"2026-08-04T12:03:00Z","payload":{"type":"user_message","message":"thanks"}}));
    fs::write(&path, lines(&rows)).unwrap();
    scan(dir, dir, Codex, &mut state, i64::MAX / 2, true).unwrap();
    assert_eq!(
        pending_in(&dir.join("final"), Codex, false).unwrap().len(),
        1
    );
    let all: Vec<Value> = pending_in(dir, Codex, false)
        .unwrap()
        .into_iter()
        .flat_map(|d| {
            let v: Value = serde_json::from_slice(&fs::read(d.path).unwrap()).unwrap();
            v["turns"].as_array().unwrap().clone()
        })
        .collect();
    let resumed = all.iter().find(|t| t["input"] == "thanks").unwrap();
    assert!(resumed.get("reply").is_none());
}
#[test]
fn a_one_time_import_keeps_an_old_sessions_last_reply() {
    let tmp = tempfile::tempdir().unwrap();
    let dir = tmp.path();
    let logs = dir.join("projects/p");
    folder(&logs).unwrap();
    let path = logs.join(format!("{SESSION}.jsonl"));
    fs::write(
        &path,
        lines(&claude_session([AT, AT, "2026-08-04T12:01:00Z"])),
    )
    .unwrap();
    let mut state = State {
        once: Some("c".repeat(64)),
        through: i64::MAX,
        snapshot: BTreeMap::from([(
            snapshot_key(&path),
            (fs::metadata(&path).unwrap().len(), compressed(&path)),
        )]),
        ..State::default()
    };
    scan(dir, dir, ClaudeCode, &mut state, i64::MAX / 2, true).unwrap();
    let turns = staged(dir);
    assert_eq!(turns.len(), 2);
    let last = pending_in(&dir.join("final"), ClaudeCode, false).unwrap();
    let v: Value = serde_json::from_slice(&fs::read(&last[0].path).unwrap()).unwrap();
    assert_eq!(v["import"], json!("c".repeat(64)));
}

fn last_of(rows: &[Value]) -> Option<reader::Turn> {
    reader::read_part(
        lines(rows).as_bytes(),
        ClaudeCode,
        None,
        &mut reader::Codex::default(),
    )
    .unwrap()
    .1
}
#[test]
fn only_a_reply_to_the_owners_own_finished_turn_is_final() {
    let rows = claude_session([AT, AT, "2026-08-04T12:01:00Z"]);
    assert!(last_of(&rows).is_some());
    // Ends on the owner's prompt.
    let mut prompt = rows.clone();
    prompt.push(thanks("2026-08-04T12:02:00Z"));
    assert!(last_of(&prompt).is_none());
    // A scheduled turn answered last.
    let mut scheduled = rows.clone();
    scheduled.push(json!({"type":"user","uuid":"sc","parentUuid":"s1","turnOrigin":"scheduled","sessionId":SESSION,"timestamp":AT,"message":{"content":"/loop check"}}));
    scheduled.push(json!({"type":"assistant","uuid":"a9","parentUuid":"sc","sessionId":SESSION,"timestamp":AT,"message":{"id":"m9","content":[{"type":"text","text":"still green"}]}}));
    assert!(last_of(&scheduled).is_none());
    // The owner interrupted mid-turn and left.
    let mut stopped = rows[..3].to_vec();
    stopped.push(json!({"type":"user","uuid":"i1","parentUuid":"a2","sessionId":SESSION,"timestamp":AT,"message":{"content":[{"type":"text","text":"[Request interrupted by user]"}]}}));
    assert!(last_of(&stopped).is_none());
    // A limit notice is not a reply.
    let mut limit = rows[..1].to_vec();
    limit.push(json!({"type":"assistant","uuid":"e1","parentUuid":"u1","isApiErrorMessage":true,"sessionId":SESSION,"timestamp":AT,"message":{"id":"e","model":"<synthetic>","content":[{"type":"text","text":"You've hit your limit"}]}}));
    assert!(last_of(&limit).is_none());
    limit.push(thanks(AT));
    limit.last_mut().unwrap()["parentUuid"] = json!("e1");
    let (turns, _) = reader::read_part(
        lines(&limit).as_bytes(),
        ClaudeCode,
        None,
        &mut reader::Codex::default(),
    )
    .unwrap();
    assert!(turns[1].reply.is_none());
    // A turn that ended on an error notice did not finish.
    let mut failed = rows.clone();
    failed.push(json!({"type":"user","uuid":"u5","parentUuid":"s1","origin":{"kind":"human"},"sessionId":SESSION,"timestamp":AT,"message":{"content":"and the timer?"}}));
    failed.push(json!({"type":"assistant","uuid":"a5","parentUuid":"u5","sessionId":SESSION,"timestamp":AT,"message":{"id":"m5","content":[{"type":"text","text":"Let me check the timer"}]}}));
    failed.push(json!({"type":"assistant","uuid":"e5","parentUuid":"a5","isApiErrorMessage":true,"sessionId":SESSION,"timestamp":AT,"message":{"id":"e","model":"<synthetic>","content":[{"type":"text","text":"API Error"}]}}));
    assert!(last_of(&failed).is_none());
    // What it had said still rides with the owner's next prompt.
    failed.push(json!({"type":"user","uuid":"u6","parentUuid":"e5","origin":{"kind":"human"},"sessionId":SESSION,"timestamp":AT,"message":{"content":"try again"}}));
    let (turns, _) = reader::read_part(
        lines(&failed).as_bytes(),
        ClaudeCode,
        None,
        &mut reader::Codex::default(),
    )
    .unwrap();
    let again = turns.iter().find(|t| t.input == "try again").unwrap();
    assert_eq!(again.reply.as_deref(), Some("Let me check the timer"));
}
#[test]
fn unsent_final_still_rides_with_the_next_prompt_and_forks_repeat_nothing() {
    let tmp = tempfile::tempdir().unwrap();
    let dir = tmp.path();
    let logs = dir.join("projects/p");
    folder(&logs).unwrap();
    let path = logs.join(format!("{SESSION}.jsonl"));
    let mut rows = claude_session([AT, AT, "2026-08-04T12:01:00Z"]);
    fs::write(&path, lines(&rows)).unwrap();
    let mut state = State {
        enabled: true,
        ..State::default()
    };
    // Never sent: the next prompt carries it.
    scan(dir, dir, ClaudeCode, &mut state, i64::MAX / 2, false).unwrap();
    rows.push(thanks("2026-08-04T12:02:00Z"));
    fs::write(&path, lines(&rows)).unwrap();
    scan(dir, dir, ClaudeCode, &mut state, i64::MAX / 2, true).unwrap();
    let turns = staged(dir);
    let resumed = turns.iter().find(|t| t["input"] == "thanks").unwrap();
    assert_eq!(resumed["reply"], "The last unit fails: beep.h is missing.");
    assert!(!dir.join("final").exists());
    // Sent, then forked into a new session with the same rows.
    let tmp = tempfile::tempdir().unwrap();
    let dir = tmp.path();
    let logs = dir.join("projects/p");
    folder(&logs).unwrap();
    let rows = claude_session([AT, AT, "2026-08-04T12:01:00Z"]);
    fs::write(logs.join(format!("{SESSION}.jsonl")), lines(&rows)).unwrap();
    let mut state = State {
        enabled: true,
        ..State::default()
    };
    scan(dir, dir, ClaudeCode, &mut state, i64::MAX / 2, true).unwrap();
    assert_eq!(
        pending_in(&dir.join("final"), ClaudeCode, false)
            .unwrap()
            .len(),
        1
    );
    let fork = "32345678-1234-1234-1234-123456789abc";
    let mut copied: Vec<Value> = rows
        .iter()
        .map(|r| {
            let mut r = r.clone();
            r["sessionId"] = json!(fork);
            r
        })
        .collect();
    fs::write(logs.join(format!("{fork}.jsonl")), lines(&copied)).unwrap();
    scan(dir, dir, ClaudeCode, &mut state, i64::MAX / 2, true).unwrap();
    assert_eq!(
        pending_in(&dir.join("final"), ClaudeCode, false)
            .unwrap()
            .len(),
        1
    );
    copied.push(thanks(AT));
    copied.last_mut().unwrap()["sessionId"] = json!(fork);
    copied.last_mut().unwrap()["uuid"] = json!("u3");
    fs::write(logs.join(format!("{fork}.jsonl")), lines(&copied)).unwrap();
    scan(dir, dir, ClaudeCode, &mut state, i64::MAX / 2, true).unwrap();
    let turns = staged(dir);
    let resumed = turns.iter().find(|t| t["input"] == "thanks").unwrap();
    assert!(resumed.get("reply").is_none());
}
#[test]
fn a_state_written_before_final_replies_loads() {
    // As written before last replies were kept.
    let old = r#"{"more":false,"resume_at":null,"pairing":"p","selected_home":null,"enabled":true,"once":null,"snapshot":{},"through":0,"files":{},"seen":["s"],"covered":[],"history_day":0,"fallback":{},"error":false}"#;
    let state: State = serde_json::from_str(old).unwrap();
    assert!(state.due.is_empty() && state.held.is_empty() && state.seen.contains("s"));
}
#[test]
fn a_reply_a_copied_session_already_carried_is_not_sent_again() {
    const REPLY: &str = "The last unit fails: beep.h is missing.";
    // The copy is read before or after the session it came from, and its
    // prompt went out now or before last replies were kept.
    for fork in [
        "02345678-1234-1234-1234-123456789abc",
        "32345678-1234-1234-1234-123456789abc",
    ] {
        for before in [false, true] {
            let tmp = tempfile::tempdir().unwrap();
            let dir = tmp.path();
            let logs = dir.join("projects/p");
            folder(&logs).unwrap();
            let rows = claude_session([AT, AT, "2026-08-04T12:01:00Z"]);
            fs::write(logs.join(format!("{SESSION}.jsonl")), lines(&rows)).unwrap();
            let mut copied: Vec<Value> = rows
                .iter()
                .chain([&thanks("2026-08-04T12:02:00Z")])
                .map(|r| {
                    let mut r = r.clone();
                    r["sessionId"] = json!(fork);
                    r
                })
                .collect();
            copied.last_mut().unwrap()["uuid"] = json!("u3");
            fs::write(logs.join(format!("{fork}.jsonl")), lines(&copied)).unwrap();
            let mut state = State {
                enabled: true,
                ..State::default()
            };
            scan(dir, dir, ClaudeCode, &mut state, i64::MAX / 2, !before).unwrap();
            if before {
                state.files.clear();
                scan(dir, dir, ClaudeCode, &mut state, i64::MAX / 2, true).unwrap();
            }
            let sent = staged(dir).iter().filter(|t| t["reply"] == REPLY).count();
            assert_eq!(sent, 1, "{fork} {before}");
            assert!(state.held.is_empty());
        }
    }
}
#[test]
fn codex_answer_a_copied_session_already_carried_is_not_sent_again() {
    for fork in [
        "00000000-0123-4567-89ab-0123456789ab",
        "ffffffff-0123-4567-89ab-0123456789ab",
    ] {
        for before in [false, true] {
            let tmp = tempfile::tempdir().unwrap();
            let dir = tmp.path();
            let logs = dir.join("sessions");
            folder(&logs).unwrap();
            let mut rows = codex();
            rows.push(json!({"type":"response_item","timestamp":"2026-08-04T12:02:00Z","payload":{"role":"assistant","type":"message","phase":"final_answer","content":[{"type":"output_text","text":"done"}]}}));
            fs::write(
                logs.join("rollout-2026-08-04T12-00-00-01234567-0123-4567-89ab-0123456789ab.jsonl"),
                lines(&rows),
            )
            .unwrap();
            rows[0]["payload"]["id"] = json!("two");
            rows.push(json!({"type":"event_msg","timestamp":"2026-08-04T12:03:00Z","payload":{"type":"user_message","message":"thanks"}}));
            fs::write(
                logs.join(format!("rollout-2026-08-04T12-00-00-{fork}.jsonl")),
                lines(&rows),
            )
            .unwrap();
            let mut state = State {
                enabled: true,
                ..State::default()
            };
            scan(dir, dir, Codex, &mut state, i64::MAX / 2, !before).unwrap();
            if before {
                state.files.clear();
                scan(dir, dir, Codex, &mut state, i64::MAX / 2, true).unwrap();
            }
            let sent = staged_for(dir, Codex)
                .iter()
                .filter(|t| t["reply"] == "done")
                .count();
            assert_eq!(sent, 1, "{fork} {before}");
        }
    }
}
#[test]
fn a_codex_turn_the_owner_stopped_has_no_last_reply() {
    let mut rows = codex();
    rows.push(json!({"type":"response_item","timestamp":"2026-08-04T12:01:00Z","payload":{"role":"assistant","type":"message","phase":"final_answer","content":[{"type":"output_text","text":"done"}]}}));
    let last = |rows: &[Value]| {
        reader::read_part(
            lines(rows).as_bytes(),
            Codex,
            None,
            &mut reader::Codex::default(),
        )
        .unwrap()
        .1
    };
    assert!(last(&rows).is_some());
    rows.push(json!({"type":"event_msg","timestamp":"2026-08-04T12:02:00Z","payload":{"type":"turn_aborted"}}));
    assert!(last(&rows).is_none());
}
#[test]
fn a_first_one_time_import_settled_before_it_reads_keeps_last_replies() {
    let tmp = tempfile::tempdir().unwrap();
    let root = tmp.path();
    let logs = root.join("claude_code/projects/p");
    folder(&logs).unwrap();
    let call = |op: &str, name: &str, token: &str| {
        dispatch_at(root, op, name, token, |agent| Ok(root.join(agent.name()))).unwrap()
    };
    let path = logs.join(format!("{SESSION}.jsonl"));
    fs::write(
        &path,
        lines(&claude_session([AT, AT, "2026-08-04T12:01:00Z"])),
    )
    .unwrap();
    File::options()
        .write(true)
        .open(&path)
        .unwrap()
        .set_modified(SystemTime::now() - std::time::Duration::from_secs(3600))
        .unwrap();
    call("once", "claude_code", "");
    let before = call("status", "", "");
    assert_eq!(before["claude_code"]["busy"], true);
    assert_eq!(before["finals"], false);
    let status = call("scan", FINALS_CAPABILITY, "one");
    assert_eq!(status["finals"], true);
    assert_eq!(status["claude_code"]["busy"], false);
    assert_eq!(status["claude_code"]["pending"], 2);
}
#[test]
fn last_replies_held_across_slices_are_sent_once_when_the_pass_ends() {
    const REPLY: &str = "The last unit fails: beep.h is missing.";
    for fork in [
        "02345678-1234-1234-1234-123456789abc",
        "32345678-1234-1234-1234-123456789abc",
    ] {
        let tmp = tempfile::tempdir().unwrap();
        let dir = tmp.path();
        let logs = dir.join("projects/p");
        folder(&logs).unwrap();
        let rows = claude_session([AT, AT, "2026-08-04T12:01:00Z"]);
        fs::write(logs.join(format!("{SESSION}.jsonl")), lines(&rows)).unwrap();
        let mut copied: Vec<Value> = rows
            .iter()
            .chain([&thanks("2026-08-04T12:02:00Z")])
            .map(|r| {
                let mut r = r.clone();
                r["sessionId"] = json!(fork);
                r
            })
            .collect();
        copied.last_mut().unwrap()["uuid"] = json!("u3");
        fs::write(logs.join(format!("{fork}.jsonl")), lines(&copied)).unwrap();
        let mut state = State {
            enabled: true,
            ..State::default()
        };
        // One session per slice, with the state saved and loaded between.
        let mut slices = 0;
        loop {
            scan_with_budget(dir, dir, ClaudeCode, &mut state, i64::MAX / 2, true, 0).unwrap();
            state = serde_json::from_slice(&serde_json::to_vec(&state).unwrap()).unwrap();
            slices += 1;
            if !state.more {
                break;
            }
            assert!(staged(dir).iter().all(|t| t["input"] != ""));
        }
        assert_eq!(slices, 2);
        let sent = staged(dir).iter().filter(|t| t["reply"] == REPLY).count();
        assert_eq!(sent, 1, "{fork}");
        assert!(state.held.is_empty());
    }
}
#[test]
fn a_turn_still_waiting_on_a_tool_has_no_last_reply_yet() {
    let rows = claude_session([AT, AT, "2026-08-04T12:01:00Z"]);
    // Said "Let me look at the timer code", then started a long command.
    assert!(last_of(&rows[..3]).is_none());
    assert!(last_of(&rows[..4]).is_none());
    assert_eq!(
        last_of(&rows).unwrap().reply.as_deref(),
        Some("The last unit fails: beep.h is missing.")
    );
    let last = |rows: &[Value]| {
        reader::read_part(
            lines(rows).as_bytes(),
            Codex,
            None,
            &mut reader::Codex::default(),
        )
        .unwrap()
        .1
    };
    let mut rows = codex();
    rows.push(json!({"type":"response_item","timestamp":"2026-08-04T12:01:00Z","payload":{"role":"assistant","type":"message","phase":"commentary","content":[{"type":"output_text","text":"running the tests"}]}}));
    rows.push(json!({"type":"response_item","timestamp":"2026-08-04T12:01:00Z","payload":{"type":"function_call","name":"shell","arguments":"{}","call_id":"c1"}}));
    assert!(last(&rows).is_none());
    rows.push(json!({"type":"response_item","timestamp":"2026-08-04T12:40:00Z","payload":{"type":"function_call_output","call_id":"c1","output":"ok"}}));
    assert!(last(&rows).is_none());
    rows.push(json!({"type":"response_item","timestamp":"2026-08-04T12:41:00Z","payload":{"role":"assistant","type":"message","phase":"final_answer","content":[{"type":"output_text","text":"all pass"}]}}));
    assert_eq!(last(&rows).unwrap().reply.as_deref(), Some("all pass"));
}

#[test]
fn once_waits_for_the_current_answer_and_keeps_its_original_quiet_cutoff() {
    for (previous, answer, mixed) in [
        ("", FINALS_CAPABILITY, false),
        ("old", FINALS_CAPABILITY, true),
        ("old", CAPABILITY, false),
    ] {
        let tmp = tempfile::tempdir().unwrap();
        let root = tmp.path();
        let call = |op: &str, source: &str, token: &str| {
            dispatch_at(root, op, source, token, |a| Ok(root.join(a.name()))).unwrap()
        };
        let logs = root.join("claude_code/projects/p");
        folder(&logs).unwrap();
        let path = logs.join(format!("{SESSION}.jsonl"));
        let rows = claude_session([AT, AT, "2026-08-04T12:01:00Z"]);
        fs::write(&path, lines(&rows)).unwrap();
        File::options()
            .write(true)
            .open(&path)
            .unwrap()
            .set_modified(SystemTime::now() - std::time::Duration::from_secs(3600))
            .unwrap();
        if mixed {
            let id = "22345678-1234-1234-1234-123456789abc";
            fs::write(
                logs.join(format!("{id}.jsonl")),
                lines(&rows)
                    .replace(SESSION, id)
                    .replace("m2", "active-answer")
                    .replace("beep.h", "active.h")
                    .replace("u1", "other"),
            )
            .unwrap();
        }
        call("finals", "", previous);
        call("scan", "", "old");
        call("once", "claude_code", "");
        let state = || load(&root.join("agent-sessions/claude_code/state.json")).unwrap();
        let initial = state();
        let pending = call("scan", "", "new");
        assert_eq!(pending["claude_code"]["busy"], true);
        assert!(call("next", "", "").is_null());
        call("trouble", "claude_code", "");
        for file in fs::read_dir(&logs).unwrap() {
            let mut f = File::options()
                .append(true)
                .open(file.unwrap().path())
                .unwrap();
            writeln!(f, "{}", thanks("2026-08-04T12:02:00Z")).unwrap();
        }
        let retry = call("scan", "", "new");
        assert_eq!(retry["claude_code"]["busy"], false);
        assert_eq!(retry["once"], true);
        assert_eq!(state().once, initial.once);
        assert_eq!(state().through, initial.through);
        assert_eq!(state().snapshot, initial.snapshot);
        let done = call("scan", answer, "new");
        assert_eq!(done["once"], false);
        let mut turns = Vec::new();
        while let Ok(d) = serde_json::from_value::<Delivery>(call("next", "", "")) {
            let batch: Value = serde_json::from_slice(&fs::read(d.path).unwrap()).unwrap();
            assert_eq!(batch["import"], json!(initial.once));
            turns.extend_from_slice(batch["turns"].as_array().unwrap());
            call("ack", &d.source, &d.token);
        }
        let prompts = turns
            .iter()
            .filter(|t| t["input"] == "Why did the build fail?")
            .count();
        assert_eq!(prompts, 1 + usize::from(mixed));
        assert_eq!(
            turns.len(),
            prompts + usize::from(answer == FINALS_CAPABILITY)
        );
        if answer == FINALS_CAPABILITY {
            let last = turns.iter().find(|t| t["input"] == "").unwrap();
            assert_eq!(last["reply"], "The last unit fails: beep.h is missing.");
            assert_eq!(last["ms"], 1785844860000_i64);
        }
        call("scan", answer, "new");
        assert!(call("next", "", "").is_null());
    }
}

#[test]
fn unknown_support_keeps_once_progress_while_continuous_work_and_retry_run() {
    let tmp = tempfile::tempdir().unwrap();
    let root = tmp.path();
    let home = root.join("claude_code");
    let logs = home.join("projects/p");
    folder(&logs).unwrap();
    for id in [SESSION, "22345678-1234-1234-1234-123456789abc"] {
        let path = logs.join(format!("{id}.jsonl"));
        fs::write(
            &path,
            lines(&claude_session([AT, AT, AT]))
                .replace(SESSION, id)
                .replace("u1", id)
                .replace("m2", &format!("last-{id}")),
        )
        .unwrap();
        File::options()
            .write(true)
            .open(path)
            .unwrap()
            .set_modified(SystemTime::now() - std::time::Duration::from_secs(3600))
            .unwrap();
    }
    let call = |op: &str, source: &str, token: &str| {
        dispatch_at(root, op, source, token, |a| Ok(root.join(a.name()))).unwrap()
    };
    call("finals", "", "pair");
    call("scan", "", "pair");
    call("once", "claude_code", "");
    let dir = root.join("agent-sessions/claude_code");
    let path = dir.join("state.json");
    let mut slice = load(&path).unwrap();
    let now = slice.through;
    scan_with_budget(&dir, &home, ClaudeCode, &mut slice, now, true, 0).unwrap();
    assert!(slice.more && !slice.held.is_empty() && !slice.seen.is_empty());
    save(&path, &serde_json::to_vec(&slice).unwrap()).unwrap();
    call("trouble", "claude_code", "");
    let other = root.join("codex/sessions");
    folder(&other).unwrap();
    fs::write(
        other.join("rollout-2026-08-04T12-00-00-01234567-0123-4567-89ab-0123456789ab.jsonl"),
        lines(&codex()),
    )
    .unwrap();
    call("on", "codex", "");
    let status = call("scan", "", "pair");
    assert_eq!(status["codex"]["pending"], 1);
    assert_eq!(call("ready", "claude_code", ""), true);
    let paused = load(&path).unwrap();
    assert_eq!(paused.once, slice.once);
    assert_eq!(paused.resume_at, slice.resume_at);
    assert_eq!(paused.seen, slice.seen);
    assert_eq!(paused.held.len(), slice.held.len());
    call("scan", FINALS_CAPABILITY, "pair");
    assert!(load(&path).unwrap().once.is_none());
    assert_eq!(staged(&dir).len(), 4);
    call("once", "claude_code", "");
    call("scan", "", "pair");
    call("off", "claude_code", "");
    let cancelled = load(&path).unwrap();
    assert!(
        cancelled.once.is_none() && cancelled.snapshot.is_empty() && cancelled.recent.is_none()
    );
    assert_eq!(
        call("scan", FINALS_CAPABILITY, "pair")["claude_code"]["pending"],
        0
    );
}

#[test]
fn a_failed_first_scan_with_finals_still_revisits_unchanged_logs() {
    let tmp = tempfile::tempdir().unwrap();
    let root = tmp.path();
    let logs = root.join("claude_code/projects/p");
    folder(&logs).unwrap();
    let path = logs.join(format!("{SESSION}.jsonl"));
    fs::write(&path, lines(&claude_session([AT, AT, AT]))).unwrap();
    File::options()
        .write(true)
        .open(path)
        .unwrap()
        .set_modified(SystemTime::now() - std::time::Duration::from_secs(3600))
        .unwrap();
    let call = |op: &str, source: &str, token: &str| {
        dispatch_at(root, op, source, token, |a| Ok(root.join(a.name())))
    };
    call("on", "claude_code", "").unwrap();
    call("scan", CAPABILITY, "pair").unwrap();
    let prompt: Delivery = serde_json::from_value(call("next", "", "").unwrap()).unwrap();
    call("ack", "claude_code", &prompt.token).unwrap();
    call("off", "claude_code", "").unwrap();
    call("once", "claude_code", "").unwrap();

    let marker = root.join("agent-sessions/finals");
    fs::create_dir(&marker).unwrap();
    assert!(call("scan", FINALS_CAPABILITY, "pair").is_err());
    fs::remove_dir(&marker).unwrap();
    assert_eq!(call("status", "", "").unwrap()["once"], true);
    assert!(call("next", "", "").unwrap().is_null());

    // Fail staging after the journal upgrades, then retry without editing the log.
    let dir = root.join("agent-sessions/claude_code");
    let obstacle = dir.join("final");
    fs::write(&obstacle, "").unwrap();
    assert!(call("scan", FINALS_CAPABILITY, "pair").is_err());
    fs::remove_file(obstacle).unwrap();
    let retry = call("status", "", "").unwrap();
    assert_eq!(retry["once"], true);
    assert_eq!(retry["claude_code"]["error"], true);
    call("scan", FINALS_CAPABILITY, "pair").unwrap();
    let turns = staged(&dir);
    assert_eq!(turns.len(), 1);
    assert_eq!(turns[0]["reply"], "The last unit fails: beep.h is missing.");
}
