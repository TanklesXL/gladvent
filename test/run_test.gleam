import gladvent/internal/cmd/run.{
  type SolveResult, ExpectInt, ExpectString, RunFailed, Solution,
}
import gleam/dynamic
import gleam/option.{None, Some}
import gleam/string
import gleeunit/should

fn solved(value: dynamic.Dynamic, execution_time: Int) -> SolveResult {
  Ok(Solution(value: value, execution_time: execution_time))
}

pub fn met_int_expectation_is_shown_by_default_test() {
  run.solve_res_to_string(
    solved(dynamic.int(1_579_939), 885),
    Some(ExpectInt(1_579_939)),
    True,
    False,
  )
  |> should.equal("✅ met expected value: 1579939 (in 885 µs)")
}

pub fn redacted_hides_met_int_expectation_test() {
  run.solve_res_to_string(
    solved(dynamic.int(1_579_939), 885),
    Some(ExpectInt(1_579_939)),
    True,
    True,
  )
  |> should.equal("✅ met expected value: [redacted] (in 885 µs)")
}

pub fn redacted_hides_met_string_expectation_test() {
  run.solve_res_to_string(
    solved(dynamic.string("secret"), 0),
    Some(ExpectString("secret")),
    False,
    True,
  )
  |> should.equal("✅ met expected value: [redacted]")
}

pub fn redacted_hides_unmet_int_expectation_test() {
  run.solve_res_to_string(
    solved(dynamic.int(3), 0),
    Some(ExpectInt(2)),
    False,
    True,
  )
  |> should.equal("❌ unmet expectation: expected [redacted], got [redacted]")
}

pub fn redacted_hides_unmet_string_expectation_test() {
  run.solve_res_to_string(
    solved(dynamic.string("wrong"), 0),
    Some(ExpectString("right")),
    False,
    True,
  )
  |> should.equal("❌ unmet expectation: expected [redacted], got [redacted]")
}

pub fn redacted_hides_value_of_unexpected_type_test() {
  let out =
    run.solve_res_to_string(
      solved(dynamic.string("hunter2"), 0),
      Some(ExpectInt(7)),
      False,
      True,
    )
  out |> string.contains("hunter2") |> should.be_false
  out |> string.contains("7") |> should.be_false
  out |> string.contains("[redacted]") |> should.be_true

  let out =
    run.solve_res_to_string(
      solved(dynamic.int(31_337), 0),
      Some(ExpectString("abc")),
      False,
      True,
    )
  out |> string.contains("31337") |> should.be_false
  out |> string.contains("abc") |> should.be_false
  out |> string.contains("[redacted]") |> should.be_true
}

pub fn redacted_hides_value_without_expectation_test() {
  run.solve_res_to_string(solved(dynamic.int(42), 885), None, True, True)
  |> should.equal("[redacted] (in 885 µs)")
}

pub fn value_without_expectation_is_shown_by_default_test() {
  run.solve_res_to_string(solved(dynamic.int(42), 885), None, True, False)
  |> should.equal("42 (in 885 µs)")
}

pub fn redacted_keeps_failures_readable_test() {
  run.solve_res_to_string(Error(RunFailed("it crashed")), None, True, True)
  |> should.equal("it crashed")
}
