// Sydney air traffic control: who may be cleared where, and who holds the crossing runways 34L and 07/25.
//
// Sector('SYD') is one sector of sky. It holds the radar picture, the runways, the emergency and the path of
// every clearance in force. A Clearance is one instruction to one flight, from proposal to read-back.
//
//   Clearance   Proposed -> Checking -> Verified -> Approved -> Active -> Completed
//                                   \-> ConflictRefused               \-> Cancelled
//
// A clearance never brings its own traffic. It asks its Sector (brief), the Sector answers with what it knows
// (check), and `sepcheck`, a pure Blood module, follows the path for 300 s against that. Approval is a second
// round trip (grant), because only the Sector can say in one step that both runways are free and take one.

module sector_record {
  import temper.* from "./temper"

  type SectorId = Id
  type TriageLevel = Quiet | Watch | Escalate
  type Row = {
    triage_level: TriageLevel,
    triage_seq: int,
    // A drill is a sector that a visitor opened, with traffic they put there. Nothing in it is live.
    drill: bool,
    opened_by: User,
    planes_json: str,
    // Where the picture is from, as its reader should be told: live, a recording, or a drill.
    picture_source: str,
    plane_count: int,
    radar_ts: Time,
    sweep_seq: int,
    proximity_alerts: int,
    runway_34l_flight: str,
    runway_34l_clearance: str,
    runway_0725_flight: str,
    runway_0725_clearance: str,
    last_wake_ts: Opt[Time],
    emergency_active: bool,
    emergency_callsign: str,
    emergency_squawk: int,
    curfew_active: bool,
    // The checked path of every clearance in force, by the clearance's id.
    active_clearances_json: str -> str,
    // Goes up with every clearance that comes into force, so a check that didn't know of one can be told.
    active_seq: int,
    grants: int,
  }
  type Msg =
    | DoCheck({ now_ms: Time, radar_ms: Time, planes_json: str, active: str -> str, emergency: bool, emergency_cs: str, active_seq: int })
    | DoGranted
    | DoGrant_refused({ source: str, reason: str })
    | DoKeep_track({ id: str, track_json: str })
  type Ask = NoAsks
  type OpenIn = { planes_json: str, picture_source: str, plane_count: int, radar_ts: Time }
  type SweepIn = {
    planes_json: str, picture_source: str, plane_count: int, radar_ts: Time, proximity_alerts: int, curfew_active: bool,
    // The first flight in the picture that squawks 7500, 7600 or 7700, or "" and 0.
    squawk_callsign: str, squawk: int,
  }
  type EmergencyIn = { callsign: str, squawk: int }
  type ClearEmergencyIn = { callsign: str, controller_role: str }
  type GrantIn = { id: str, callsign: str, runway: str, active_seq: int, track_json: str }
  type TrackIn = { id: str, track_json: str }
  type ReleaseIn = { id: str }

  pure val record: RecordDecl = { name: "Sector", status: "triage_level" }
  pure val moves: List[MoveDecl[TriageLevel]] = [
    { name: "open_sector", from: FirstMove },
    { name: "open_drill", from: FirstMove },
    { name: "sweep", from: Statuses([Quiet, Watch, Escalate]) },
    { name: "declare_emergency", from: Statuses([Quiet, Watch, Escalate]) },
    { name: "clear_emergency", from: Statuses([Escalate]) },
    { name: "brief", from: Statuses([Quiet, Watch, Escalate]) },
    { name: "grant", from: Statuses([Quiet, Watch, Escalate]) },
    { name: "keep_track", from: Statuses([Quiet, Watch, Escalate]) },
    { name: "release", from: Statuses([Quiet, Watch, Escalate]) },
  ]
  pure val marks: List[Mark] = [
    StatusSays({ status: "Quiet", says: "Quiet" }),
    StatusSays({ status: "Watch", says: "Aircraft close together" }),
    StatusSays({ status: "Escalate", says: "Emergency" }),
    MoveSays({ move: "sweep", says: "Take in a radar sweep" }),
    MoveSays({ move: "declare_emergency", says: "Declare an emergency" }),
    MoveSays({ move: "clear_emergency", says: "End the emergency" }),
  ]

  pure def is_emergency_squawk(code: int): bool = code == 7700 or code == 7600 or code == 7500
  pure def level_of(emergency: bool, close_pairs: int): TriageLevel =
    if (emergency) Escalate else if (close_pairs > 0) Watch else Quiet
  pure def bump(yes: bool): int = if (yes) 1 else 0

  pure def is_own_drill(t: Row, c: Ctx): bool = t.drill and Some(t.opened_by) == acting_for(c)

  pure def opened(i: OpenIn, drill: bool, c: Ctx): Move[Row, Do, Msg, Ask] = {
    next: {
      triage_level: Quiet, triage_seq: 0, drill: drill, opened_by: caller_user(c),
      planes_json: i.planes_json, picture_source: if (drill) "drill" else i.picture_source, plane_count: i.plane_count, radar_ts: i.radar_ts, sweep_seq: 0, proximity_alerts: 0,
      runway_34l_flight: "", runway_34l_clearance: "", runway_0725_flight: "", runway_0725_clearance: "", last_wake_ts: None,
      emergency_active: false, emergency_callsign: "", emergency_squawk: 0, curfew_active: false,
      active_clearances_json: Map(), active_seq: 0, grants: 0,
    },
    follow: [],
  }
  pure def open_sector_guard(i: OpenIn, c: Ctx): bool = and {
    require(i.plane_count >= 0, "A picture has no fewer than 0 aircraft."),
    require(i.radar_ts <= c.now, "A radar picture is not from the future."),
  }
  pure def open_sector_apply(i: OpenIn, c: Ctx): Move[Row, Do, Msg, Ask] = opened(i, false, c)
  pure def open_drill_guard(i: OpenIn, c: Ctx): bool = and {
    require(i.plane_count >= 0, "A picture has no fewer than 0 aircraft."),
    require(i.radar_ts <= c.now, "A radar picture is not from the future."),
  }
  pure def open_drill_apply(i: OpenIn, c: Ctx): Move[Row, Do, Msg, Ask] = opened(i, true, c)

  // A squawk of 7500, 7600 or 7700 in the picture is an emergency by itself. Only a controller ends one.
  pure def sweep_guard(t: Row, i: SweepIn, c: Ctx): bool = and {
    require(i.plane_count >= 0 and i.proximity_alerts >= 0, "A picture counts from 0."),
    require(i.radar_ts > t.radar_ts, "This picture is no newer than the one the sector has."),
    require(i.radar_ts <= c.now, "A radar picture is not from the future."),
    require(i.squawk == 0 or (is_emergency_squawk(i.squawk) and i.squawk_callsign != ""), "An emergency squawk is 7700, 7600 or 7500, and is some flight's."),
  }
  pure def sweep_apply(t: Row, i: SweepIn, c: Ctx): Move[Row, Do, Msg, Ask] = {
    val begins = i.squawk != 0 and not(t.emergency_active)
    val level = level_of(t.emergency_active or begins, i.proximity_alerts)
    {
      next: {
        ...t,
        planes_json: i.planes_json, picture_source: if (t.drill) "drill" else i.picture_source,
        plane_count: i.plane_count, radar_ts: i.radar_ts, sweep_seq: t.sweep_seq + 1,
        proximity_alerts: i.proximity_alerts, curfew_active: i.curfew_active,
        emergency_active: t.emergency_active or begins,
        emergency_callsign: if (begins) i.squawk_callsign else t.emergency_callsign,
        emergency_squawk: if (begins) i.squawk else t.emergency_squawk,
        triage_level: level,
        triage_seq: t.triage_seq + bump(level != t.triage_level),
      },
      follow: [],
    }
  }

  pure def declare_emergency_guard(t: Row, i: EmergencyIn, c: Ctx): bool = and {
    require(not(t.emergency_active), "This sector already has an emergency."),
    require(i.callsign != "", "An emergency is some flight's."),
    require(is_emergency_squawk(i.squawk), "An emergency squawk is 7700, 7600 or 7500."),
  }
  pure def declare_emergency_apply(t: Row, i: EmergencyIn, c: Ctx): Move[Row, Do, Msg, Ask] = {
    next: {
      ...t, emergency_active: true, emergency_callsign: i.callsign, emergency_squawk: i.squawk,
      triage_level: Escalate, triage_seq: t.triage_seq + bump(t.triage_level != Escalate),
    },
    follow: [],
  }

  pure def clear_emergency_guard(t: Row, i: ClearEmergencyIn, c: Ctx): bool = and {
    require(t.emergency_active, "This sector has no emergency."),
    require(i.callsign == t.emergency_callsign, "Name the flight whose emergency it is."),
    require(i.controller_role == "EMG", "Only the emergency controller ends an emergency."),
  }
  pure def clear_emergency_apply(t: Row, i: ClearEmergencyIn, c: Ctx): Move[Row, Do, Msg, Ask] = {
    next: {
      ...t, emergency_active: false, emergency_callsign: "", emergency_squawk: 0,
      triage_level: level_of(false, t.proximity_alerts), triage_seq: t.triage_seq + 1,
    },
    follow: [],
  }

  // What the separation check is to be made against. The clearance that asks has no say in it.
  pure def brief_guard(t: Row, i: NoInput, c: Ctx): bool = require(by_message(c), "Only a clearance asks to be checked.")
  pure def brief_apply(t: Row, i: NoInput, c: Ctx): Move[Row, Do, Msg, Ask] = {
    next: t,
    follow: [
      SendToRecord({
        to: sender(c), record: "Clearance", paths: no_paths,
        msg: DoCheck({
          now_ms: c.now, radar_ms: t.radar_ts, planes_json: t.planes_json, active: t.active_clearances_json,
          emergency: t.emergency_active, emergency_cs: t.emergency_callsign, active_seq: t.active_seq,
        }),
      }),
    ],
  }

  pure def waits_for_wake(t: Row, c: Ctx): bool = match t.last_wake_ts {
    | Some(at) => c.now < after(at, seconds(120))
    | None => false
  }
  pure def holder(t: Row): str = if (t.runway_34l_flight != "") t.runway_34l_flight else t.runway_0725_flight

  // Why this clearance can't come into force now, or "".
  pure def refusal(t: Row, i: GrantIn, c: Ctx): str =
    if (t.emergency_active and i.callsign != t.emergency_callsign) "emergency_hold"
    else if (i.runway != "" and (t.runway_34l_flight != "" or t.runway_0725_flight != "")) "crossing_runway"
    else if (i.runway != "" and t.curfew_active and not(t.emergency_active)) "curfew"
    else if (i.runway != "" and waits_for_wake(t, c) and not(t.emergency_active)) "wake"
    else if (i.active_seq != t.active_seq) "changed"
    else ""
  pure def in_words(t: Row, source: str): str =
    if (source == "emergency_hold") format("{} has declared an emergency, and routine clearances wait for it.", [t.emergency_callsign])
    else if (source == "crossing_runway") format("Runways 34L and 07/25 cross, and {} holds {}.", [holder(t), if (t.runway_34l_flight != "") "34L" else "07/25"])
    else if (source == "curfew") "Sydney's curfew runs from 23:00 to 06:00, and only an emergency gets a runway."
    else if (source == "wake") "Wake turbulence: 120 s have to pass between two runway clearances."
    else "Another clearance came into force after this one was checked. Propose it again."

  pure def grant_guard(t: Row, i: GrantIn, c: Ctx): bool = and {
    require(by_message(c), "Only an approved clearance asks for a runway."),
    require(i.callsign != "", "A clearance is some flight's."),
    require(i.runway == "" or i.runway == "34L" or i.runway == "07/25", "The runways are 34L and 07/25."),
  }
  pure def grant_apply(t: Row, i: GrantIn, c: Ctx): Move[Row, Do, Msg, Ask] =
    if (refusal(t, i, c) == "") {
      next: {
        ...t,
        runway_34l_flight: if (i.runway == "34L") i.callsign else t.runway_34l_flight,
        runway_34l_clearance: if (i.runway == "34L") i.id else t.runway_34l_clearance,
        runway_0725_flight: if (i.runway == "07/25") i.callsign else t.runway_0725_flight,
        runway_0725_clearance: if (i.runway == "07/25") i.id else t.runway_0725_clearance,
        last_wake_ts: if (i.runway == "") t.last_wake_ts else Some(c.now),
        active_seq: t.active_seq + 1,
        grants: t.grants + 1,
      },
      follow: [
        SendToRecord({ to: own_id(c), record: "Sector", msg: DoKeep_track({ id: i.id, track_json: i.track_json }), paths: no_paths }),
        SendToRecord({ to: sender(c), record: "Clearance", msg: DoGranted(Nothing), paths: no_paths }),
      ],
    } else {
      next: t,
      follow: [
        SendToRecord({
          to: sender(c), record: "Clearance", paths: no_paths,
          msg: DoGrant_refused({ source: refusal(t, i, c), reason: in_words(t, refusal(t, i, c)) }),
        }),
      ],
    }

  // The other half of a grant. A message is delivered in the transaction of the move that sends it, so nobody
  // sees the runway given and the path not yet there. The solver isn't told of maps, and with the map in a move
  // of its own it knows everything that `grant` does to the runways.
  pure def keep_track_guard(t: Row, i: TrackIn, c: Ctx): bool = require(by_message(c) and sender(c) == own_id(c), "The sector keeps its own paths.")
  pure def keep_track_apply(t: Row, i: TrackIn, c: Ctx): Move[Row, Do, Msg, Ask] = {
    next: { ...t, active_clearances_json: t.active_clearances_json.put(i.id, i.track_json) },
    follow: [],
  }

  // Frees what this clearance held, which may be nothing.
  pure def release_guard(t: Row, i: ReleaseIn, c: Ctx): bool = and {
    require(by_message(c), "A clearance gives back its own runway."),
    require(i.id != "", "Name the clearance."),
  }
  pure def release_apply(t: Row, i: ReleaseIn, c: Ctx): Move[Row, Do, Msg, Ask] = {
    next: {
      ...t,
      runway_34l_flight: if (t.runway_34l_clearance == i.id) "" else t.runway_34l_flight,
      runway_34l_clearance: if (t.runway_34l_clearance == i.id) "" else t.runway_34l_clearance,
      runway_0725_flight: if (t.runway_0725_clearance == i.id) "" else t.runway_0725_flight,
      runway_0725_clearance: if (t.runway_0725_clearance == i.id) "" else t.runway_0725_clearance,
      active_clearances_json: t.active_clearances_json.remove(i.id),
    },
    follow: [],
  }

  val crossing_runway_exclusive: bool = rule(
    every(sector_record_rows, s => s.runway_34l_flight == "" or s.runway_0725_flight == ""),
    "Runways 34L and 07/25 cross, and are never both held.")
  val emergency_squawk_valid: bool = rule(
    every(sector_record_rows, s => not(s.emergency_active) or s.emergency_squawk == 7700 or s.emergency_squawk == 7600 or s.emergency_squawk == 7500),
    "An emergency squawks 7700, 7600 or 7500.")
  val emergency_escalates: bool = rule(
    every(sector_record_rows, s => s.emergency_active == (s.triage_level == Escalate)),
    "A sector is at Escalate for as long as it has an emergency, and no longer.")
  pure def monotonic_sweep_and_triage(before: Row, after: Row): bool = step_rule(
    after.sweep_seq >= before.sweep_seq and after.triage_seq >= before.triage_seq,
    "The counts of sweeps and of triage changes never go back.")
  pure def routine_cannot_override_emergency(before: Row, after: Row): bool = step_rule(
    not(before.emergency_active) or and {
      after.runway_34l_flight == before.runway_34l_flight or after.runway_34l_flight == "" or after.runway_34l_flight == before.emergency_callsign,
      after.runway_0725_flight == before.runway_0725_flight or after.runway_0725_flight == "" or after.runway_0725_flight == before.emergency_callsign,
      after.grants == before.grants or (after.emergency_active and after.emergency_callsign == before.emergency_callsign),
    },
    "In an emergency only its own flight is given a runway, and no clearance ends the emergency.")
}

module clearance_record {
  import temper.* from "./temper"
  import sector_record as sector_record

  type ClearanceId = Id
  type ClearanceStatus = Proposed | Checking | Verified | ConflictRefused | Approved | Active | Completed | Cancelled
  type Row = {
    status: ClearanceStatus,
    sector: sector_record::SectorId,
    callsign: str,
    controller_role: str,
    proposed_by: User,
    proposed_at: Time,
    approved_by: Opt[User],
    target_alt_ft: int,
    // -1 keeps the heading or the speed that the flight has.
    target_hdg_deg: int,
    target_spd_kt: int,
    runway: str,
    is_emergency: bool,
    active_seq: int,
    sep_verified: bool,
    verified_at: Opt[Time],
    // The least separation the check found, both of one moment. 99999 with nobody else in the sky.
    min_sep_nm_x100: int,
    min_sep_ft: int,
    closest_with: str,
    // In how many seconds that moment comes, or -1.
    closest_at_s: int,
    conflict_source: str,
    conflict_with: str,
    conflict_step: int,
    conflict_reason: str,
    track_json: str,
    readback_confirmed: bool,
  }
  type SepAsk = {
    now_ms: Time, radar_ms: Time, callsign: str, role: str, source: str, alt: int, hdg: int, spd: int,
    planes_json: str, active: str -> str, emergency: bool, emergency_cs: str, clr_version: int,
  }
  type Msg =
    | DoBrief
    | DoGrant({ id: str, callsign: str, runway: str, active_seq: int, track_json: str })
    | DoRelease({ id: str })
  type Ask = AskSep(SepAsk)
  type ProposeIn = {
    sector: sector_record::SectorId, callsign: str, controller_role: str,
    target_alt_ft: int, target_hdg_deg: int, target_spd_kt: int, runway: str,
  }
  type CheckIn = { now_ms: Time, radar_ms: Time, planes_json: str, active: str -> str, emergency: bool, emergency_cs: str, active_seq: int }
  type SepIn = {
    approved: bool, why: str, conflict_source: str, conflict_with: str, conflict_step: int,
    min_sep_nm_x100: int, min_sep_ft: int, closest_with: str, closest_at_s: int, track_json: str,
  }
  type ApproveIn = { controller_role: str }
  type RefusedIn = { source: str, reason: str }

  pure val record: RecordDecl = { name: "Clearance", status: "status" }
  pure val moves: List[MoveDecl[ClearanceStatus]] = [
    { name: "propose", from: FirstMove },
    { name: "check", from: Statuses([Proposed]) },
    { name: "sep_passed", from: Statuses([Checking]) },
    { name: "sep_failed", from: Statuses([Checking]) },
    { name: "check_lost", from: Statuses([Proposed, Checking]) },
    { name: "approve", from: Statuses([Verified]) },
    { name: "granted", from: Statuses([Verified]) },
    { name: "grant_refused", from: Statuses([Verified]) },
    { name: "grant_lost", from: Statuses([Verified]) },
    { name: "readback", from: Statuses([Approved]) },
    { name: "complete", from: Statuses([Active]) },
    { name: "cancel", from: Statuses([Proposed, Checking, Verified, Approved, Active]) },
  ]
  pure val to_sector: Paths = { applied: [], failed: ["check_lost"], unknown: ["check_lost"], refused: ["check_lost"] }
  pure val to_check: Paths = { applied: ["sep_passed", "sep_failed", "check_lost"], failed: ["check_lost"], unknown: ["check_lost"], refused: ["check_lost"] }
  pure val to_grant: Paths = { applied: [], failed: ["grant_lost"], unknown: ["grant_lost"], refused: ["grant_lost"] }
  pure val marks: List[Mark] = [
    Indexed("callsign"),
    StatusSays({ status: "ConflictRefused", says: "Refused" }),
    MoveSays({ move: "propose", says: "Propose a clearance" }),
    MoveSays({ move: "approve", says: "Approve" }),
    MoveSays({ move: "readback", says: "The pilot read it back" }),
    MoveSays({ move: "complete", says: "Done" }),
    MoveSays({ move: "cancel", says: "Cancel" }),
  ]

  pure def is_role(role: str): bool = role == "APP" or role == "TWR" or role == "DEP" or role == "EMG"
  pure def is_separated(nm_x100: int, ft: int): bool = nm_x100 >= 500 or ft >= 1000
  // Asked for, and the Sector has not answered yet.
  pure def is_waiting(t: Row): bool = t.status == Verified and t.approved_by != None
  pure def is_in_force(t: Row): bool = t.status == Approved or t.status == Active

  pure def propose_guard(i: ProposeIn, c: Ctx): bool = and {
    require(i.callsign != "", "A clearance is some flight's."),
    require(is_role(i.controller_role), "The controllers are APP, TWR, DEP and EMG."),
    require(i.target_alt_ft >= 0 and i.target_alt_ft <= 60000, "A target altitude is 0 to 60,000 ft."),
    require(i.runway == "" or i.runway == "34L" or i.runway == "07/25", "The runways are 34L and 07/25."),
    require(i.runway == "" or i.controller_role == "TWR" or i.controller_role == "EMG", "Only the tower and the emergency controller give a runway."),
  }
  pure def propose_apply(i: ProposeIn, c: Ctx): Move[Row, Do, Msg, Ask] = {
    next: {
      status: Proposed, sector: i.sector, callsign: i.callsign, controller_role: i.controller_role,
      proposed_by: caller_user(c), proposed_at: c.now, approved_by: None,
      target_alt_ft: i.target_alt_ft, target_hdg_deg: i.target_hdg_deg, target_spd_kt: i.target_spd_kt, runway: i.runway,
      is_emergency: false, active_seq: 0, sep_verified: false, verified_at: None, min_sep_nm_x100: 0, min_sep_ft: 0, closest_with: "", closest_at_s: -1,
      conflict_source: "", conflict_with: "", conflict_step: -1, conflict_reason: "", track_json: "", readback_confirmed: false,
    },
    follow: [SendToRecord({ to: i.sector, msg: DoBrief(Nothing), paths: to_sector })],
  }

  pure def check_guard(t: Row, i: CheckIn, c: Ctx): bool = require(by_message(c), "The sector says what to check against.")
  pure def check_apply(t: Row, i: CheckIn, c: Ctx): Move[Row, Do, Msg, Ask] = {
    next: { ...t, status: Checking, is_emergency: i.emergency and i.emergency_cs == t.callsign, active_seq: i.active_seq },
    follow: [
      RunModule({
        mod: "sepcheck", paths: to_check,
        input: AskSep({
          now_ms: i.now_ms, radar_ms: i.radar_ms, callsign: t.callsign,
          // The module was written for APP, TWR, DEP and FLOW. The emergency controller asks as FLOW.
          role: if (t.controller_role == "EMG") "FLOW" else t.controller_role, source: "controller",
          alt: t.target_alt_ft, hdg: t.target_hdg_deg, spd: t.target_spd_kt,
          planes_json: i.planes_json, active: i.active, emergency: i.emergency, emergency_cs: i.emergency_cs, clr_version: i.active_seq,
        }),
      }),
    ],
  }

  pure def sep_passed_guard(t: Row, i: SepIn, c: Ctx): bool = and {
    require(by_module_answer(c), "Only the separation check passes a clearance."),
    require(i.approved, "The separation check refused it."),
    require(is_separated(i.min_sep_nm_x100, i.min_sep_ft), "A clearance keeps 5 nm or 1,000 ft."),
  }
  pure def sep_passed_apply(t: Row, i: SepIn, c: Ctx): Move[Row, Do, Msg, Ask] = {
    next: {
      ...t, status: Verified, sep_verified: true, verified_at: Some(c.now), min_sep_nm_x100: i.min_sep_nm_x100, min_sep_ft: i.min_sep_ft,
      closest_with: i.closest_with, closest_at_s: i.closest_at_s, conflict_reason: "", track_json: i.track_json,
    },
    follow: [],
  }
  pure def sep_failed_guard(t: Row, i: SepIn, c: Ctx): bool = and {
    require(by_module_answer(c), "Only the separation check refuses a clearance."),
    require(not(i.approved), "The separation check approved it."),
  }
  pure def sep_failed_apply(t: Row, i: SepIn, c: Ctx): Move[Row, Do, Msg, Ask] = {
    next: {
      ...t, status: ConflictRefused, min_sep_nm_x100: i.min_sep_nm_x100, min_sep_ft: i.min_sep_ft, closest_with: i.closest_with, closest_at_s: i.closest_at_s,
      conflict_source: i.conflict_source, conflict_with: i.conflict_with, conflict_step: i.conflict_step, conflict_reason: i.why,
    },
    follow: [],
  }
  pure def check_lost_guard(t: Row, i: NoInput, c: Ctx): bool = require(by_effect_answer(c), "A check is lost when no answer comes.")
  pure def check_lost_apply(t: Row, i: NoInput, c: Ctx): Move[Row, Do, Msg, Ask] = {
    next: { ...t, status: ConflictRefused, conflict_source: "not_checked", conflict_reason: "The separation check gave no answer, so nothing is cleared." },
    follow: [],
  }

  // One person may both propose and approve as the same controller. Under another controller's name it takes
  // another person.
  pure def approve_guard(t: Row, i: ApproveIn, c: Ctx): bool = and {
    require(is_role(i.controller_role), "The controllers are APP, TWR, DEP and EMG."),
    require(t.sep_verified, "Separation has not been verified."),
    require(t.target_alt_ft >= 3000 or t.is_emergency, "Sydney's minimum safe altitude is 3,000 ft."),
    require(t.approved_by == None, "The sector is already being asked."),
    require(i.controller_role == t.controller_role or caller_user(c) != t.proposed_by, "Another controller's approval has to come from another person."),
    require(match t.verified_at { | Some(at) => c.now <= after(at, seconds(90)) | None => false }, "The check is older than 90 s. Propose it again."),
  }
  pure def approve_apply(t: Row, i: ApproveIn, c: Ctx): Move[Row, Do, Msg, Ask] = {
    next: { ...t, status: Verified, approved_by: Some(caller_user(c)) },
    follow: [
      SendToRecord({
        to: t.sector, paths: to_grant,
        msg: DoGrant({ id: as_text(own_id(c)), callsign: t.callsign, runway: t.runway, active_seq: t.active_seq, track_json: t.track_json }),
      }),
    ],
  }
  pure def granted_guard(t: Row, i: NoInput, c: Ctx): bool = and {
    require(by_message(c), "The sector grants a clearance."),
    require(t.approved_by != None, "Nobody approved this."),
  }
  pure def granted_apply(t: Row, i: NoInput, c: Ctx): Move[Row, Do, Msg, Ask] = { next: { ...t, status: Approved }, follow: [] }
  pure def grant_refused_guard(t: Row, i: RefusedIn, c: Ctx): bool = and {
    require(by_message(c), "The sector refuses a clearance."),
    require(t.approved_by != None, "Nobody approved this."),
  }
  pure def grant_refused_apply(t: Row, i: RefusedIn, c: Ctx): Move[Row, Do, Msg, Ask] = {
    next: { ...t, status: ConflictRefused, approved_by: None, conflict_source: i.source, conflict_reason: i.reason },
    follow: [],
  }
  // The Sector may have granted it all the same, so it is told to take it back.
  pure def grant_lost_guard(t: Row, i: NoInput, c: Ctx): bool = and {
    require(by_effect_answer(c), "A grant is lost when no answer comes."),
    require(t.approved_by != None, "Nobody approved this."),
  }
  pure def grant_lost_apply(t: Row, i: NoInput, c: Ctx): Move[Row, Do, Msg, Ask] = {
    next: { ...t, status: ConflictRefused, approved_by: None, conflict_source: "not_granted", conflict_reason: "The sector gave no answer, so nothing is cleared." },
    follow: [SendToRecord({ to: t.sector, msg: DoRelease({ id: as_text(own_id(c)) }), paths: no_paths })],
  }

  pure def readback_guard(t: Row, i: NoInput, c: Ctx): bool = true
  pure def readback_apply(t: Row, i: NoInput, c: Ctx): Move[Row, Do, Msg, Ask] = {
    next: { ...t, status: Active, readback_confirmed: true }, follow: [],
  }
  pure def complete_guard(t: Row, i: NoInput, c: Ctx): bool = true
  pure def complete_apply(t: Row, i: NoInput, c: Ctx): Move[Row, Do, Msg, Ask] = {
    next: { ...t, status: Completed },
    follow: [SendToRecord({ to: t.sector, msg: DoRelease({ id: as_text(own_id(c)) }), paths: no_paths })],
  }
  pure def cancel_guard(t: Row, i: NoInput, c: Ctx): bool = require(not(is_waiting(t)), "The sector is being asked. Cancel it when the answer is here.")
  pure def cancel_apply(t: Row, i: NoInput, c: Ctx): Move[Row, Do, Msg, Ask] = {
    next: { ...t, status: Cancelled, readback_confirmed: false },
    follow: if (is_in_force(t)) [SendToRecord({ to: t.sector, msg: DoRelease({ id: as_text(own_id(c)) }), paths: no_paths })] else [],
  }

  // The first two also hold while the Sector is being asked, so what it grants is in order already.
  val active_clearance_msa_floor: bool = rule(
    every(clearance_record_rows, r => not(is_in_force(r) or is_waiting(r)) or r.is_emergency or r.target_alt_ft >= 3000),
    "Every routine clearance in force is at 3,000 ft or above.")
  val active_clearance_sep_verified: bool = rule(
    every(clearance_record_rows, r => and {
      not(is_in_force(r) or is_waiting(r)) or r.sep_verified,
      not(r.sep_verified) or r.min_sep_nm_x100 >= 500 or r.min_sep_ft >= 1000,
    }),
    "Every clearance in force passed the separation check, with 5 nm or 1,000 ft.")
  val readback_only_approved: bool = rule(
    every(clearance_record_rows, r => not(r.readback_confirmed) or r.status == Active or r.status == Completed),
    "A pilot reads back only a clearance that was approved.")
  val in_force_was_approved: bool = rule(
    every(clearance_record_rows, r => not(is_in_force(r)) or r.approved_by != None),
    "Somebody approved every clearance in force.")
  val checked_before_approved: bool = rule(
    every(clearance_record_rows, r => (r.status != Proposed and r.status != Checking) or (not(r.sep_verified) and r.approved_by == None)),
    "Nothing is verified or approved before its check is done.")
}

module sydney_atc {
  import temper.* from "./temper"
  import sector_record as sector_record
  import clearance_record as clearance_record

  type SepIn = {
    now_ms: Time, radar_ms: Time, callsign: str, role: str, source: str, alt: int, hdg: int, spd: int,
    planes_json: str, active: str -> str, emergency: bool, emergency_cs: str, clr_version: int,
  }
  type SepOut = {
    approved: bool, why: str, conflict_source: str, conflict_with: str, conflict_step: int,
    min_sep_nm_x100: int, min_sep_ft: int, closest_with: str, closest_at_s: int, track_json: str,
  }
  // The hash is the BLAKE3 of wasm/sepcheck.wasm, and the runner runs no other file.
  pure val modules: List[ModuleDecl] = [
    { name: "sepcheck", source_hash: "a3158c07b88cf2d5e18068463f5e5c45d57784dc850d23a105f230e190544b2d", form: PureModule, input: "SepIn", answer: "SepOut", constraints: [] },
  ]
  pure val roles: List[str] = ["owner", "feeder"]
  pure val statements: List[Statement] = [
    { decide: Permit, who: HasRole("owner"), what: ChangesOfApp(AppPropose), when: Always },
    { decide: Permit, who: HasRole("owner"), what: ChangesOfApp(AppDeploy), when: Always },
    // Only the radar feed brings live traffic and live emergencies. A visitor brings both to a drill of their own.
    { decide: Permit, who: HasRole("feeder"), what: MovesOf({ record: "Sector", moves: ["open_sector", "sweep", "declare_emergency"] }), when: Always },
    { decide: Permit, who: CallerPerson, what: MovesOf({ record: "Sector", moves: ["sweep", "declare_emergency"] }), when: WhenHolds("is_own_drill") },
    { decide: Permit, who: CallerPerson, what: MovesOf({ record: "Sector", moves: ["open_drill", "clear_emergency", "brief", "grant", "keep_track", "release"] }), when: Always },
    { decide: Permit, who: CallerPerson, what: MovesOf({ record: "Clearance", moves: [
        "propose", "check", "sep_passed", "sep_failed", "check_lost", "approve", "granted", "grant_refused", "grant_lost",
        "readback", "complete", "cancel"] }), when: Always },
    { decide: Permit, who: CallerPerson, what: ReadsOf({ record: "Sector", fields: AllFields }), when: Always },
    { decide: Permit, who: CallerPerson, what: ReadsOf({ record: "Clearance", fields: AllFields }), when: Always },
    { decide: Permit, who: HasRole("feeder"), what: ReadsOf({ record: "Sector", fields: AllFields }), when: Always },
  ]
}
