-- Written by tools/blood-to-lean from the Blood source. Change that, not this.
import Blood

set_option linter.unusedVariables false
set_option autoImplicit false

-- apps/sydney-atc/sepcheck/types.blood:136
def sepcheck.NO_TRAFFIC : Blood.I64 := (Blood.lit 99999)

-- apps/sydney-atc/sepcheck/types.blood:91
structure sepcheck.Answer where
  ok : Bool := true
  approved : Bool := false
  callsign : String
  role : String
  source : String
  why : String
  conflict_with : String := ""
  alt : Blood.I64
  hdg : Blood.I64
  spd : Blood.I64
  priority : Blood.I64
  violations : Blood.I64 := (Blood.lit 0)
  steps : Blood.I64 := (Blood.lit 0)
  min_alt_ft : Blood.I64 := (Blood.lit 0)
  age_s : Blood.I64 := (Blood.lit 0)
  x : Blood.I64 := (Blood.lit 0)
  y : Blood.I64 := (Blood.lit 0)
  alt60 : Blood.I64 := (Blood.lit 0)
  vx : Blood.I64 := (Blood.lit 0)
  vy : Blood.I64 := (Blood.lit 0)
  rate : Blood.I64 := (Blood.lit 0)
  target60 : Blood.I64 := (Blood.lit 0)
  has_target : Bool := false
  t0 : Blood.I64 := (Blood.lit 0)
  clr_version : Blood.I64
  conflict_source : String
  conflict_step : Blood.I64 := (Blood.lit (-1))
  min_sep_nm_x100 : Blood.I64 := sepcheck.NO_TRAFFIC
  min_sep_ft : Blood.I64 := sepcheck.NO_TRAFFIC
  closest_with : String := ""
  closest_source : String := ""
  closest_at_s : Blood.I64 := (Blood.lit (-1))
  track_json : String := ""
deriving DecidableEq

-- apps/sydney-atc/sepcheck/types.blood:13
structure sepcheck.Plane where
  x : Blood.I64
  y : Blood.I64
  alt : Blood.I64
  vx : Blood.I64
  vy : Blood.I64
  rate : Blood.I64
  squawk : Blood.I64
  gs : Blood.I64
  trk : Blood.I64
deriving DecidableEq

-- apps/sydney-atc/sepcheck/types.blood:27
structure sepcheck.Cleared where
  callsign : String
  role : String
  x : Blood.I64
  y : Blood.I64
  alt60 : Blood.I64
  vx : Blood.I64
  vy : Blood.I64
  rate : Blood.I64
  target60 : Blood.I64
  has_target : Bool
  t0 : Blood.I64
  «until» : Blood.I64
deriving DecidableEq

-- apps/sydney-atc/sepcheck/types.blood:44
structure sepcheck.Input where
  age_ms : Blood.I64
  picture_s : Blood.I64
  callsign : String
  role : String
  source : String
  alt : Blood.I64
  hdg : Blood.I64
  spd : Blood.I64
  own : (Option sepcheck.Plane)
  others : (List (String × sepcheck.Plane))
  active : (List (String × sepcheck.Cleared))
  emergency : Bool
  emergency_cs : String
  clr_version : Blood.I64

-- apps/sydney-atc/sepcheck/flight.blood:11
structure sepcheck.Path where
  x : Blood.I64
  y : Blood.I64
  vx : Blood.I64
  vy : Blood.I64
  alt60 : Blood.I64
  rate : Blood.I64
  target60 : Blood.I64
  has_target : Bool
deriving DecidableEq

-- apps/sydney-atc/sepcheck/types.blood:64
inductive sepcheck.Source where
  | Nothing
  | LiveTraffic
  | ActiveClearance
  | MsaFloor
  | StaleRadar
  | Emergency
  | Request
deriving DecidableEq

-- apps/sydney-atc/sepcheck/check.blood:18
structure sepcheck.No where
  source : sepcheck.Source
  why : String

-- apps/sydney-atc/sepcheck/check.blood:143
def sepcheck.no (source : sepcheck.Source) (why : String) : Blood.M sepcheck.No := do
  pure ({ source := source, why := why } : sepcheck.No)

-- apps/sydney-atc/sepcheck/check.blood:12
def sepcheck.PICTURE_MAX_S : Blood.I64 := (Blood.lit 90)

-- apps/sydney-atc/sepcheck/check.blood:145
def sepcheck.within (x : Blood.I64) (lo : Blood.I64) (hi : Blood.I64) : Blood.M Bool := do
  pure ((Blood.ge x lo) && (Blood.le x hi))

-- apps/sydney-atc/sepcheck/check.blood:150
def sepcheck.is_near (x : Blood.I64) (y : Blood.I64) (vx : Blood.I64) (vy : Blood.I64) (rate : Blood.I64) : Blood.M Bool := do
  (do if (← (do if (← (do if (← (do if (← (sepcheck.within x (Blood.lit (-400000000)) (Blood.lit 400000000))) then (sepcheck.within y (Blood.lit (-400000000)) (Blood.lit 400000000)) else pure false)) then (sepcheck.within vx (Blood.lit (-1500000)) (Blood.lit 1500000)) else pure false)) then (sepcheck.within vy (Blood.lit (-1500000)) (Blood.lit 1500000)) else pure false)) then (sepcheck.within rate (Blood.lit (-30000)) (Blood.lit 30000)) else pure false)

-- apps/sydney-atc/sepcheck/check.blood:148
def sepcheck.is_possible (p : sepcheck.Plane) : Blood.M Bool := do
  (do if (← (sepcheck.is_near p.x p.y p.vx p.vy p.rate)) then (sepcheck.within p.alt (Blood.lit (-2000)) (Blood.lit 99000)) else pure false)

-- apps/sydney-atc/sepcheck/flight.blood:23
def sepcheck.Plane.path (p : sepcheck.Plane) : Blood.M sepcheck.Path := do
  pure ({ x := p.x, y := p.y, vx := p.vx, vy := p.vy, alt60 := (← (Blood.mul (Blood.lit 60) p.alt)), rate := p.rate, target60 := (Blood.lit 0), has_target := false } : sepcheck.Path)

-- apps/sydney-atc/sepcheck/flight.blood:25
def sepcheck.Cleared.path (c : sepcheck.Cleared) : Blood.M sepcheck.Path := do
  pure ({ x := c.x, y := c.y, vx := c.vx, vy := c.vy, alt60 := c.alt60, rate := c.rate, target60 := c.target60, has_target := c.has_target } : sepcheck.Path)

-- apps/sydney-atc/sepcheck/flight.blood:73
def sepcheck.SINES : (List Blood.I64) := [(Blood.lit 0), (Blood.lit 175), (Blood.lit 349), (Blood.lit 523), (Blood.lit 698), (Blood.lit 872), (Blood.lit 1045), (Blood.lit 1219), (Blood.lit 1392), (Blood.lit 1564), (Blood.lit 1736), (Blood.lit 1908), (Blood.lit 2079), (Blood.lit 2250), (Blood.lit 2419), (Blood.lit 2588), (Blood.lit 2756), (Blood.lit 2924), (Blood.lit 3090), (Blood.lit 3256), (Blood.lit 3420), (Blood.lit 3584), (Blood.lit 3746), (Blood.lit 3907), (Blood.lit 4067), (Blood.lit 4226), (Blood.lit 4384), (Blood.lit 4540), (Blood.lit 4695), (Blood.lit 4848), (Blood.lit 5000), (Blood.lit 5150), (Blood.lit 5299), (Blood.lit 5446), (Blood.lit 5592), (Blood.lit 5736), (Blood.lit 5878), (Blood.lit 6018), (Blood.lit 6157), (Blood.lit 6293), (Blood.lit 6428), (Blood.lit 6561), (Blood.lit 6691), (Blood.lit 6820), (Blood.lit 6947), (Blood.lit 7071), (Blood.lit 7193), (Blood.lit 7314), (Blood.lit 7431), (Blood.lit 7547), (Blood.lit 7660), (Blood.lit 7771), (Blood.lit 7880), (Blood.lit 7986), (Blood.lit 8090), (Blood.lit 8192), (Blood.lit 8290), (Blood.lit 8387), (Blood.lit 8480), (Blood.lit 8572), (Blood.lit 8660), (Blood.lit 8746), (Blood.lit 8829), (Blood.lit 8910), (Blood.lit 8988), (Blood.lit 9063), (Blood.lit 9135), (Blood.lit 9205), (Blood.lit 9272), (Blood.lit 9336), (Blood.lit 9397), (Blood.lit 9455), (Blood.lit 9511), (Blood.lit 9563), (Blood.lit 9613), (Blood.lit 9659), (Blood.lit 9703), (Blood.lit 9744), (Blood.lit 9781), (Blood.lit 9816), (Blood.lit 9848), (Blood.lit 9877), (Blood.lit 9903), (Blood.lit 9925), (Blood.lit 9945), (Blood.lit 9962), (Blood.lit 9976), (Blood.lit 9986), (Blood.lit 9994), (Blood.lit 9998), (Blood.lit 10000)]

-- apps/sydney-atc/sepcheck/flight.blood:87
def sepcheck.sin_e4 (deg : Blood.I64) : Blood.M Blood.I64 := do
  let half ← (Blood.rem deg (Blood.lit 180))
  let sine ← (Blood.at sepcheck.SINES (Blood.toU64 (← (do
      if (Blood.gt half (Blood.lit 90)) then
        (Blood.sub (Blood.lit 180) half)
      else
        pure half))))
  if (Blood.gt deg (Blood.lit 180)) then
    (Blood.neg sine)
  else
    pure sine

-- apps/sydney-atc/sepcheck/flight.blood:93
def sepcheck.cos_e4 (deg : Blood.I64) : Blood.M Blood.I64 := do
  (sepcheck.sin_e4 (← (Blood.rem (← (Blood.add deg (Blood.lit 90))) (Blood.lit 360))))

-- apps/sydney-atc/sepcheck/check.blood:15
def sepcheck.CLEARED_RATE : Blood.I64 := (Blood.lit 1500)

-- apps/sydney-atc/sepcheck/check.blood:155
def sepcheck.is_current (c : sepcheck.Cleared) (picture_s : Blood.I64) : Blood.M Bool := do
  (do if (((← (do if (← (do if (← (sepcheck.is_near c.x c.y c.vx c.vy c.rate)) then (sepcheck.within c.alt60 (Blood.lit (-6000000)) (Blood.lit 6000000)) else pure false)) then (sepcheck.within c.target60 (Blood.lit (-6000000)) (Blood.lit 6000000)) else pure false)) && (Blood.ge c.t0 (Blood.lit 0))) && (Blood.le c.t0 picture_s)) then pure (Blood.le (← (Blood.sub picture_s c.t0)) (Blood.lit 600)) else pure false)

-- apps/sydney-atc/sepcheck/check.blood:115
def sepcheck.cleared_path (i : sepcheck.Input) (priority : Blood.I64) : Blood.M (Except sepcheck.No (sepcheck.Path × Blood.I64)) := do
  if (!(i.role matches "APP" | "TWR" | "DEP" | "FLOW")) then
    return .error (← (sepcheck.no .Request "Only the APP, TWR, DEP or FLOW controller asks for a clearance."))
  let age_s ← (Blood.div i.age_ms (Blood.lit 1000))
  if ((Blood.gt i.age_ms (← (Blood.mul (Blood.lit 1000) sepcheck.PICTURE_MAX_S))) || (Blood.lt age_s (Blood.lit 0))) then
    return .error (← (sepcheck.no .StaleRadar "The traffic picture is older than 90 s; wait for the next sweep."))
  let (some own) := i.own
    |
      return .error (← (sepcheck.no .Request "That callsign is not in the live ADS-B picture."))
  if (i.emergency && (Blood.lt priority (Blood.lit 100))) then
    return .error (← (sepcheck.no .Emergency "A sector emergency is active; routine clearances wait until it is resolved."))
  if ((i.alt != (Blood.lit (-1))) && (Blood.lt i.alt (Blood.lit 3000))) then
    return .error (← (sepcheck.no .MsaFloor "The target is below Sydney's locked 3,000 ft minimum safe altitude."))
  if (Blood.gt i.alt (Blood.lit 45000)) then
    return .error (← (sepcheck.no .Request "The target altitude is outside 3,000 to 45,000 ft."))
  if (← (do if (!(← (sepcheck.within i.hdg (Blood.lit (-1)) (Blood.lit 359)))) then pure true else (do if (i.spd != (Blood.lit (-1))) then pure (!(← (sepcheck.within i.spd (Blood.lit 100) (Blood.lit 600)))) else pure false))) then
    return .error (← (sepcheck.no .Request "A heading is 0 to 359 degrees and a speed 100 to 600 kt."))
  if (!(← (sepcheck.within i.picture_s (Blood.lit 0) (Blood.lit 1000000000000)))) then
    return .error (← (sepcheck.no .Request "The picture time is out of range."))
  if (← (do if (← (do if (!(← (sepcheck.is_possible own))) then pure true else pure (!(← (sepcheck.within own.gs (Blood.lit 0) (Blood.lit 1500000)))))) then pure true else pure (!(← (sepcheck.within own.trk (Blood.lit 0) (Blood.lit 359)))))) then
    return .error (← (sepcheck.no .Request "The aircraft's ADS-B state is out of range."))
  let mut path ← (own.path)
  if ((i.hdg != (Blood.lit (-1))) || (i.spd != (Blood.lit (-1)))) then
    let heading := (if (i.hdg == (Blood.lit (-1))) then own.trk else i.hdg)
    let speed ←
        if (i.spd == (Blood.lit (-1))) then
          pure own.gs
        else
          (Blood.mul (Blood.lit 1000) i.spd)
    path := { path with vx := (← (Blood.div (← (Blood.mul speed (← (sepcheck.sin_e4 heading)))) (Blood.lit 10000))) }
    path := { path with vy := (← (Blood.div (← (Blood.mul speed (← (sepcheck.cos_e4 heading)))) (Blood.lit 10000))) }
  if (i.alt != (Blood.lit (-1))) then
    path := { path with has_target := true }
    path := { path with target60 := (← (Blood.mul (Blood.lit 60) i.alt)) }
    path := { path with rate := (← (do
        if (Blood.gt path.target60 path.alt60) then
          pure sepcheck.CLEARED_RATE
        else
          if (Blood.lt path.target60 path.alt60) then
            (Blood.neg sepcheck.CLEARED_RATE)
          else
            pure (Blood.lit 0))) }
  for (_, p) in i.others do
    if (!(← (sepcheck.is_possible p))) then
      return .error (← (sepcheck.no .Request "Traffic in the picture is out of range."))
  for (_, c) in i.active do
    if (!(← (sepcheck.is_current c i.picture_s))) then
      return .error (← (sepcheck.no .Request "An active clearance is out of range or stale."))
  pure (.ok (path, age_s))

-- apps/sydney-atc/sepcheck/types.blood:77
def sepcheck.Source.text (s : sepcheck.Source) : Blood.M String := do
  match s with
  | .Nothing =>
      pure ""
  | .LiveTraffic =>
      pure "live_traffic"
  | .ActiveClearance =>
      pure "active_clearance"
  | .MsaFloor =>
      pure "msa_floor"
  | .StaleRadar =>
      pure "stale_radar"
  | .Emergency =>
      pure "emergency_hold"
  | .Request =>
      pure "request"

-- apps/sydney-atc/sepcheck/check.blood:78
def sepcheck.refusal (i : sepcheck.Input) (priority : Blood.I64) (source : sepcheck.Source) (why : String) : Blood.M sepcheck.Answer := do
  pure ({ callsign := i.callsign, role := i.role, source := i.source, why := why, alt := i.alt, hdg := i.hdg, spd := i.spd, priority := priority, clr_version := i.clr_version, conflict_source := (← (sepcheck.Source.text source)) } : sepcheck.Answer)

-- apps/sydney-atc/sepcheck/flight.blood:35
structure sepcheck.Gap where
  ground_sq : Blood.U64
  height60 : Blood.I64
deriving DecidableEq

-- apps/sydney-atc/sepcheck/check.blood:21
structure sepcheck.Sweep where
  violations : Blood.I64 := (Blood.lit 0)
  is_low : Bool := false
  lowest60 : Blood.I64 := (Blood.lit 36000000)
  conflict_with : String := ""
  conflict_source : sepcheck.Source := .Nothing
  first_step : Blood.I64 := (Blood.lit (-1))
  least : (Option sepcheck.Gap) := none
  closest_with : String := ""
  closest_source : sepcheck.Source := .Nothing
  closest_step : Blood.I64 := (Blood.lit 0)

-- apps/sydney-atc/sepcheck/check.blood:8
def sepcheck.STEPS : Blood.I64 := (Blood.lit 21)

-- apps/sydney-atc/sepcheck/check.blood:9
def sepcheck.STEP_S : Blood.I64 := (Blood.lit 15)

-- apps/sydney-atc/sepcheck/flight.blood:28
def sepcheck.Path.alt60_at (p : sepcheck.Path) (t : Blood.I64) : Blood.M Blood.I64 := do
  let flown ← (Blood.add p.alt60 (← (Blood.mul p.rate t)))
  if (p.has_target && (((Blood.gt p.rate (Blood.lit 0)) && (Blood.gt flown p.target60)) || ((Blood.lt p.rate (Blood.lit 0)) && (Blood.lt flown p.target60)))) then
    pure p.target60
  else
    pure flown

-- apps/sydney-atc/sepcheck/flight.blood:7
def sepcheck.FLOOR60 : Blood.I64 := (Blood.lit 180000)

-- apps/sydney-atc/sepcheck/check.blood:189
def sepcheck.Sweep.count (s : sepcheck.Sweep) (step : Blood.I64) : Blood.M sepcheck.Sweep := do
  let mut s := s
  s := { s with violations := (← (Blood.add s.violations (Blood.lit 1))) }
  if (s.first_step == (Blood.lit (-1))) then
    s := { s with first_step := step }
  pure s

-- apps/sydney-atc/sepcheck/flight.blood:45
def sepcheck.gap_between (a : sepcheck.Path) (ta : Blood.I64) (b : sepcheck.Path) (tb : Blood.I64) : Blood.M sepcheck.Gap := do
  let dx := (Blood.unsignedAbs (← (Blood.sub (← (Blood.add a.x (← (Blood.mul a.vx ta)))) (← (Blood.add b.x (← (Blood.mul b.vx tb)))))))
  let dy := (Blood.unsignedAbs (← (Blood.sub (← (Blood.add a.y (← (Blood.mul a.vy ta)))) (← (Blood.add b.y (← (Blood.mul b.vy tb)))))))
  pure ({ ground_sq := (← (Blood.add (← (Blood.mul dx dx)) (← (Blood.mul dy dy)))), height60 := (← (Blood.abs (← (Blood.sub (← (sepcheck.Path.alt60_at a ta)) (← (sepcheck.Path.alt60_at b tb)))))) } : sepcheck.Gap)

-- apps/sydney-atc/sepcheck/flight.blood:58
def sepcheck.Gap.room (g : sepcheck.Gap) : Blood.M (Blood.U64 × Blood.U64) := do
  let height ← (Blood.mul (Blood.toU64 (Blood.min g.height60 (Blood.lit 9600000))) (Blood.lit 300))
  let height_sq ← (Blood.mul height height)
  if (Blood.gt g.ground_sq height_sq) then
    pure (g.ground_sq, height_sq)
  else
    pure (height_sq, g.ground_sq)

-- apps/sydney-atc/sepcheck/check.blood:202
def sepcheck.Sweep.measure (s : sepcheck.Sweep) (step : Blood.I64) (gap : sepcheck.Gap) («with» : String) (source : sepcheck.Source) : Blood.M sepcheck.Sweep := do
  let mut s := s
  let is_least ←
      match s.least with
      | (some least) =>
          pure (Blood.lt (← (sepcheck.Gap.room gap)) (← (sepcheck.Gap.room least)))
      | _ =>
          pure true
  if (!is_least) then
    return s
  s := { s with least := (some gap) }
  s := { s with closest_with := «with» }
  s := { s with closest_source := source }
  s := { s with closest_step := step }
  pure s

-- apps/sydney-atc/sepcheck/flight.blood:54
def sepcheck.SAFE_SQ : Blood.U64 := (Blood.lit 324000000000000)

-- apps/sydney-atc/sepcheck/flight.blood:6
def sepcheck.FT1000 : Blood.I64 := (Blood.lit 60000)

-- apps/sydney-atc/sepcheck/flight.blood:52
def sepcheck.Gap.is_safe (g : sepcheck.Gap) : Blood.M Bool := do
  pure ((Blood.ge g.ground_sq sepcheck.SAFE_SQ) || (Blood.ge g.height60 sepcheck.FT1000))

-- apps/sydney-atc/sepcheck/check.blood:195
def sepcheck.Sweep.conflict (s : sepcheck.Sweep) (step : Blood.I64) («with» : String) (source : sepcheck.Source) : Blood.M sepcheck.Sweep := do
  let mut s := s
  s := (← (sepcheck.Sweep.count s step))
  if (s.conflict_source matches .Nothing) then
    s := { s with conflict_source := source }
  if (Blood.isEmpty s.conflict_with) then
    s := { s with conflict_with := «with» }
  pure s

-- apps/sydney-atc/sepcheck/check.blood:164
def sepcheck.follow (path : sepcheck.Path) (i : sepcheck.Input) (age_s : Blood.I64) : Blood.M sepcheck.Sweep := do
  let mut s := ({  } : sepcheck.Sweep)
  let others ← (Blood.each i.others (fun (_, p) => do pure (some (← (p.path)))))
  let cleared ← (Blood.each i.active (fun (_, c) => do pure (some (← (c.path)))))
  for k in (Blood.range (Blood.lit 0) sepcheck.STEPS) do
    let t ← (Blood.add age_s (← (Blood.mul sepcheck.STEP_S k)))
    let alt60 ← (sepcheck.Path.alt60_at path t)
    s := { s with lowest60 := (Blood.min s.lowest60 alt60) }
    if (Blood.lt alt60 sepcheck.FLOOR60) then
      s := { s with is_low := true }
      s := (← (sepcheck.Sweep.count s k))
    let mut is_clear := true
    for j in (Blood.range (Blood.lit 0) (Blood.len others)) do
      let gap ← (sepcheck.gap_between path t (← (Blood.at others j)) t)
      s := (← (sepcheck.Sweep.measure s k gap (← (Blood.at i.others j)).1 .LiveTraffic))
      if ((!(← (sepcheck.Gap.is_safe gap))) && is_clear) then
        is_clear := false
        s := (← (sepcheck.Sweep.conflict s k (← (Blood.at i.others j)).1 .LiveTraffic))
    is_clear := true
    for j in (Blood.range (Blood.lit 0) (Blood.len cleared)) do
      let gap ← (sepcheck.gap_between path t (← (Blood.at cleared j)) (← (Blood.add (← (Blood.sub i.picture_s (← (Blood.at i.active j)).2.t0)) t)))
      s := (← (sepcheck.Sweep.measure s k gap (← (Blood.at i.active j)).1 .ActiveClearance))
      if ((!(← (sepcheck.Gap.is_safe gap))) && is_clear) then
        is_clear := false
        s := (← (sepcheck.Sweep.conflict s k (← (Blood.at i.active j)).1 .ActiveClearance))
  pure s

-- apps/sydney-atc/sepcheck/flight.blood:66
def sepcheck.Gap.nm_x100 (g : sepcheck.Gap) : Blood.M Blood.I64 := do
  pure (Blood.toI64 (← (Blood.div (Blood.isqrt g.ground_sq) (Blood.lit 36000))))

-- apps/sydney-atc/sepcheck/flight.blood:68
def sepcheck.Gap.feet (g : sepcheck.Gap) : Blood.M Blood.I64 := do
  (Blood.div g.height60 (Blood.lit 60))

-- apps/sydney-atc/sepcheck/check.blood:94
def sepcheck.track_of (i : sepcheck.Input) (p : sepcheck.Path) : Blood.M sepcheck.Cleared := do
  pure ({ callsign := i.callsign, role := i.role, x := p.x, y := p.y, alt60 := p.alt60, vx := p.vx, vy := p.vy, rate := p.rate, target60 := p.target60, has_target := p.has_target, t0 := i.picture_s, «until» := (← (Blood.add i.picture_s (← (Blood.mul sepcheck.STEP_S (← (Blood.sub sepcheck.STEPS (Blood.lit 1))))))) } : sepcheck.Cleared)

-- apps/sydney-atc/sepcheck/check.blood:34
def sepcheck.check (i : sepcheck.Input) : Blood.M sepcheck.Answer := do
  let priority : Blood.I64 := (if (i.emergency && (i.emergency_cs == i.callsign)) then (Blood.lit 100) else (Blood.lit 0))
  let (path, age_s) ←
      match (← (sepcheck.cleared_path i priority)) with
      | .ok it => pure it
      | .error { source := source, why := why } =>
          return (← (sepcheck.refusal i priority source why))
  let s ← (sepcheck.follow path i age_s)
  let is_safe := (s.violations == (Blood.lit 0))
  let source : sepcheck.Source := (if s.is_low then .MsaFloor else s.conflict_source)
  let why : String := (if is_safe then "System 0 approved: 5 nm or 1,000 ft from all live traffic and active clearances, and at or above 3,000 ft, at all 21 steps." else (if s.is_low then "The cleared path goes below Sydney's 3,000 ft floor within 300 s." else "The cleared path loses both 5 nm and 1,000 ft from other traffic within 300 s."))
  let mut a := ({ (← (sepcheck.refusal i priority source why)) with approved := is_safe, conflict_with := s.conflict_with, violations := s.violations, steps := sepcheck.STEPS, min_alt_ft := (← (Blood.div s.lowest60 (Blood.lit 60))), age_s := age_s, x := path.x, y := path.y, alt60 := path.alt60, vx := path.vx, vy := path.vy, rate := path.rate, target60 := path.target60, has_target := path.has_target, t0 := i.picture_s, conflict_step := s.first_step } : sepcheck.Answer)
  match s.least with
  | (some gap) =>
      a := { a with min_sep_nm_x100 := (← (sepcheck.Gap.nm_x100 gap)) }
      a := { a with min_sep_ft := (← (sepcheck.Gap.feet gap)) }
      a := { a with closest_with := s.closest_with }
      a := { a with closest_source := (← (sepcheck.Source.text s.closest_source)) }
      a := { a with closest_at_s := (← (Blood.mul sepcheck.STEP_S s.closest_step)) }
  | _ =>
      pure ()
  if is_safe then
    a := { a with track_json := (Blood.jsonEncode (← (sepcheck.track_of i path))) }
  pure a
