import PolicyProofs
import SepcheckProofs
import Lean

/-!
Prints what every theorem rests on, and fails if that is anything but Lean's own three axioms. `sorry`,
`native_decide` and an `axiom` of ours would each show here.
-/

open Lean Elab Command

#eval show CommandElabM Unit from do
  let env ← getEnv
  let mut names : Array Name := #[]
  for (name, info) in env.constants.map₁.toList do
    let ours := (`PolicyProofs).isPrefixOf name || (`SepcheckProofs).isPrefixOf name
    if ours && info matches .thmInfo _ && !name.isInternalDetail then names := names.push name
  if names.size < 40 then throwError "only {names.size} theorems were found"
  for name in names.qsort (·.toString < ·.toString) do
    elabCommand (← `(#print axioms $(mkIdent name)))
    for ax in ← liftCoreM (collectAxioms name) do
      unless [``propext, ``Quot.sound, ``Classical.choice].contains ax do throwError "{name} rests on {ax}"
  logInfo m!"{names.size} theorems, and no axiom but Lean's own"
