import exception
import filepath
import gladvent/internal/cmd.{Ending, Endless}
import gladvent/internal/input
import gladvent/internal/parse.{type Day}
import gladvent/internal/runners
import gladvent/internal/util
import gleam
import gleam/dict
import gleam/dynamic.{type Dynamic}
import gleam/dynamic/decode
import gleam/erlang/atom
import gleam/erlang/charlist.{type Charlist}
import gleam/int
import gleam/list
import gleam/option.{type Option}
import gleam/package_interface
import gleam/result
import gleam/string
import glint
import simplifile
import snag.{type Result, type Snag}
import spinner
import tom

type AsyncResult =
  gleam.Result(RunResult, String)

type RunErr {
  FailedToReadInput(String)
  FailedToParseInput(String)
  FailedToGetRunner(snag.Snag)
  Unregistered(Day)
  Other(String)
}

type RunResult =
  gleam.Result(#(SolveResult, SolveResult), RunErr)

pub type SolveErr {
  Undef
  RunFailed(String)
}

pub type SolveResult =
  gleam.Result(Solution, SolveErr)

pub type Solution {
  Solution(value: Dynamic, execution_time: Int)
}

fn run_err_to_snag(err: RunErr) -> Snag {
  case err {
    Unregistered(day) ->
      snag.new("day" <> " " <> int.to_string(day) <> " " <> "unregistered")
    FailedToReadInput(input_path) ->
      snag.new("failed to read input file: " <> input_path)
    FailedToParseInput(err) -> snag.new("failed to parse input: " <> err)
    FailedToGetRunner(s) -> snag.layer(s, "failed to get runner")
    Other(s) -> snag.new(s)
  }
}

type Direction {
  // Leading
  // Trailing
  Both
}

fn string_trim(s: String, dir: Direction, sub: String) -> String {
  do_trim(s, dir, charlist.from_string(sub))
}

@external(erlang, "string", "trim")
fn do_trim(a: String, b: Direction, c: Charlist) -> String

/// Converts any Gleam data into `Dynamic` data.
///
@external(erlang, "runners_ffi", "identity")
fn dynamic_from(a: anything) -> Dynamic

fn do(
  year: Int,
  day: Day,
  package: package_interface.Package,
  allow_crash: Bool,
  input_kind: input.Kind,
) -> RunResult {
  use #(pt_1, pt_2, parse) <- result.try(
    runners.get_day(package, year, day)
    |> result.map_error(FailedToGetRunner),
  )

  let input_path = input.get_file_path(year, day, input_kind)
  use input <- result.try(
    input_path
    |> simplifile.read()
    |> result.map(string_trim(_, Both, "\n"))
    |> result.replace_error(FailedToReadInput(input_path)),
  )

  let parse = option.unwrap(parse, dynamic_from)

  case allow_crash {
    True -> {
      let input = parse(input)
      Ok(#(Ok(solve(pt_1, input)), Ok(solve(pt_2, input))))
    }
    False -> {
      use input <- result.try(
        fn() { parse(input) }
        |> exception.rescue
        |> result.map_error(crash_to_string)
        |> result.map_error(FailedToParseInput),
      )
      let pt_1 =
        fn() { solve(pt_1, input) }
        |> exception.rescue
        |> result.map_error(crash_to_solve_err)
      let pt_2 =
        fn() { solve(pt_2, input) }
        |> exception.rescue
        |> result.map_error(crash_to_solve_err)
      Ok(#(pt_1, pt_2))
    }
  }
}

fn solve(solver: fn(a) -> Dynamic, input: a) -> Solution {
  let #(execution_time, value) = util.timed(fn() { solver(input) })
  Solution(value, execution_time)
}

fn crash_to_dyn(err: exception.Exception) -> dynamic.Dynamic {
  case err {
    exception.Errored(dyn) | exception.Exited(dyn) | exception.Thrown(dyn) ->
      dyn
  }
}

type GleamErr {
  GleamErr(
    gleam_error: atom.Atom,
    module: String,
    function: String,
    line: Int,
    message: String,
  )
}

fn decode_gleam_err(dyn: dynamic.Dynamic) {
  decode.run(dyn, {
    use gleam_error <- decode.field(atom.create("gleam_error"), atom.decoder())
    use module <- decode.field(atom.create("module"), decode.string)
    use function <- decode.field(atom.create("function"), decode.string)
    use line <- decode.field(atom.create("line"), decode.int)
    use message <- decode.field(atom.create("message"), decode.string)

    decode.success(GleamErr(gleam_error, module, function, line, message))
  })
}

fn gleam_err_to_string(g: GleamErr) -> String {
  string.join(
    [
      "error:",
      atom.to_string(g.gleam_error),
      "-",
      g.message,
      "in module",
      g.module,
      "in function",
      g.function,
      "at line",
      int.to_string(g.line),
    ],
    " ",
  )
}

fn crash_to_string(err: exception.Exception) -> String {
  crash_to_dyn(err)
  |> decode_gleam_err()
  |> result.map(gleam_err_to_string)
  |> result.lazy_unwrap(fn() {
    "run failed for some reason: " <> string.inspect(err)
  })
}

fn crash_to_solve_err(err: exception.Exception) -> SolveErr {
  err
  |> crash_to_string
  |> RunFailed
}

fn solve_err_to_string(solve_err: SolveErr) -> String {
  case solve_err {
    Undef -> "function undefined"
    RunFailed(s) -> s
  }
}

const redacted_value = "[redacted]"

/// Replaces `value` with a placeholder when `redacted` is set, so that results
/// can be shared without giving away the answers.
fn hide(value: String, redacted: Bool) -> String {
  case redacted {
    True -> redacted_value
    False -> value
  }
}

pub fn solve_res_to_string(
  res: SolveResult,
  expectation: option.Option(Expectation),
  timed: Bool,
  redacted: Bool,
) -> String {
  let result = {
    use solution <- result.map(res |> result.map_error(solve_err_to_string))
    option.lazy_unwrap(
      {
        use expect <- option.map(expectation)
        case expect {
          ExpectInt(expect) -> {
            case decode.run(solution.value, decode.int) {
              Ok(i) if expect == i ->
                "✅ met expected value: "
                <> hide(int.to_string(i), redacted)
                <> exec_time_suffix(solution, timed)
              Ok(i) ->
                "❌ unmet expectation: expected "
                <> hide(int.to_string(expect), redacted)
                <> ", got "
                <> hide(int.to_string(i), redacted)
              Error(_) ->
                "❌ expected "
                <> hide(int.to_string(expect), redacted)
                <> ", got non-integer value of "
                <> hide(string.inspect(res), redacted)
            }
          }
          ExpectString(expect) -> {
            case decode.run(solution.value, decode.string) {
              Ok(s) if expect == s ->
                "✅ met expected value: "
                <> hide(s, redacted)
                <> exec_time_suffix(solution, timed)
              Ok(s) ->
                "❌ unmet expectation: expected "
                <> hide(expect, redacted)
                <> ", got "
                <> hide(s, redacted)
              Error(_) ->
                "❌ expected "
                <> hide(expect, redacted)
                <> ", got non-string value of "
                <> hide(string.inspect(res), redacted)
            }
          }
        }
      },
      or: fn() {
        hide(string.inspect(solution.value), redacted)
        <> exec_time_suffix(solution, timed)
      },
    )
  }

  case result {
    Ok(a) -> a
    Error(a) -> a
  }
}

fn exec_time_suffix(solution: Solution, timed: Bool) -> String {
  case timed {
    True -> " (in " <> format_execution_time(solution.execution_time) <> ")"
    False -> ""
  }
}

fn format_execution_time(execution_time: Int) -> String {
  let #(divisor, precision, unit) = case execution_time {
    t if t > 1_000_000 -> #(1_000_000.0, 3, " s")
    t if t > 1000 -> #(1000.0, 3, " ms")
    _ -> #(1.0, 0, " µs")
  }
  util.format_float(int.to_float(execution_time) /. divisor, precision) <> unit
}

import gleam/pair

fn collect_async(
  year: Int,
  x: #(Day, AsyncResult),
  expectations: Option(dict.Dict(String, tom.Toml)),
  timed: Bool,
  redacted: Bool,
) -> String {
  let expect = fn(key) {
    use ex <- option.then(expectations)
    toml_decode_expectation(ex, [int.to_string(x.0), key])
    |> option.from_result
  }

  x
  |> pair.map_second(result.map_error(_, Other))
  |> pair.map_second(result.flatten)
  |> collect(year, _, expect("pt_1"), expect("pt_2"), timed, redacted)
}

fn collect(
  year: Int,
  x: #(Day, RunResult),
  expect_pt_1: Option(Expectation),
  expect_pt_2: Option(Expectation),
  timed: Bool,
  redacted: Bool,
) -> String {
  let day = int.to_string(x.0)
  case x.1 {
    Ok(#(res_1, res_2)) ->
      "Ran "
      <> int.to_string(year)
      <> " day "
      <> day
      <> ":\n"
      <> "  Part 1: "
      <> solve_res_to_string(res_1, expect_pt_1, timed, redacted)
      <> "\n"
      <> "  Part 2: "
      <> solve_res_to_string(res_2, expect_pt_2, timed, redacted)

    Error(err) ->
      err
      |> run_err_to_snag
      |> snag.layer("Failed to run " <> int.to_string(year) <> " day " <> day)
      |> snag.pretty_print()
  }
}

// ----- CLI -----

pub fn timeout_flag() {
  use i <- glint.flag_constraint(
    glint.int_flag("timeout")
    |> glint.flag_help("Run with specified timeout"),
  )

  case i > 0 {
    True -> Ok(i)
    False -> snag.error("timeout value must greater than zero")
  }
}

pub fn allow_crash_flag() {
  glint.bool_flag("allow-crash")
  |> glint.flag_default(False)
  |> glint.flag_help("Don't catch exceptions thrown by runners.")
}

pub fn timed_flag() {
  glint.bool_flag("timed")
  |> glint.flag_default(False)
  |> glint.flag_help(
    "Display solution execution time.

The time displayed does not include any work done in a 'parse' function.",
  )
}

pub fn redacted_flag() {
  glint.bool_flag("redacted")
  |> glint.flag_default(False)
  |> glint.flag_help(
    "Hide solution values in the output.

Useful for sharing results (for example together with '--timed') without revealing the answers.",
  )
}

pub fn run_command() -> glint.Command(Result(List(String))) {
  use <- glint.command_help("Run the specified days")
  use <- glint.unnamed_args(glint.MinArgs(1))
  use example_flag <- glint.flag(
    glint.bool_flag("example")
    |> glint.flag_default(False)
    |> glint.flag_help(
      "Run solutions against example inputs (found at input/<year>/<day>.example.txt)",
    ),
  )
  use _, args, flags <- glint.command()
  use days <- result.try(parse.days(args))
  let days = util.deduplicate_sort(days)
  let assert Ok(year) = glint.get_flag(flags, cmd.year_flag())
  let assert Ok(allow_crash) = glint.get_flag(flags, allow_crash_flag())
  let assert Ok(timed) = glint.get_flag(flags, timed_flag())
  let assert Ok(redacted) = glint.get_flag(flags, redacted_flag())
  let assert Ok(input_kind) = case example_flag(flags) {
    Error(a) -> Error(a)
    Ok(True) -> Ok(input.Example)
    _ -> Ok(input.Puzzle)
  }

  let spinner =
    spinner.new(
      "running days "
      <> string.join(args, ", ")
      <> " in "
      <> int.to_string(year),
    )
    |> spinner.start()

  use <- util.defer(do: fn() { spinner.stop(spinner) })

  let timing =
    glint.get_flag(flags, timeout_flag())
    |> result.map(Ending)
    |> result.unwrap(Endless)

  use gleam_toml <- result.try(read_gleam_toml())

  let expectations = case input_kind {
    input.Puzzle ->
      option.from_result(
        tom.get_table(gleam_toml, ["gladvent", int.to_string(year)]),
      )
    input.Example -> option.None
  }

  use package <- result.map(
    runners.pkg_interface()
    |> snag.context("failed to generate package interface"),
  )

  days
  |> cmd.exec(
    timing,
    do(year, _, package, allow_crash, input_kind),
    collect_async(year, _, expectations, timed, redacted),
  )
}

pub fn run_all_command() -> glint.Command(Result(List(String))) {
  use <- glint.command_help("Run all registered days")
  use <- glint.unnamed_args(glint.EqArgs(0))
  use _, _, flags <- glint.command()

  let assert Ok(year) = glint.get_flag(flags, cmd.year_flag())
  let assert Ok(allow_crash) = glint.get_flag(flags, allow_crash_flag())
  let assert Ok(timed) = glint.get_flag(flags, timed_flag())
  let assert Ok(redacted) = glint.get_flag(flags, redacted_flag())

  let spinner =
    spinner.new("running all days in " <> int.to_string(year))
    |> spinner.start()

  use <- util.defer(do: fn() { spinner.stop(spinner) })

  let timing =
    glint.get_flag(flags, timeout_flag())
    |> result.map(Ending)
    |> result.unwrap(Endless)

  use gleam_toml <- result.try(read_gleam_toml())

  let expectations =
    option.from_result(
      tom.get_table(gleam_toml, ["gladvent", int.to_string(year)]),
    )

  use package <- result.map(
    runners.pkg_interface()
    |> snag.context("failed to generate package interface"),
  )

  package.modules
  |> dict.keys
  |> list.filter_map(fn(k) {
    use day <- result.try(string.split_once(
      k,
      "aoc_" <> int.to_string(year) <> "/day_",
    ))
    day.1
    |> parse.day
    |> result.replace_error(Nil)
  })
  |> list.sort(int.compare)
  |> cmd.exec(
    timing,
    do(year, _, package, allow_crash, input.Puzzle),
    collect_async(year, _, expectations, timed, redacted),
  )
}

fn read_gleam_toml() {
  filepath.join(cmd.root(), "gleam.toml")
  |> simplifile.read
  |> result.map_error(fn(e) {
    string.inspect(e)
    |> snag.new
    |> snag.layer("failed to read gleam.toml")
  })
  |> result.try(fn(data) {
    data
    |> tom.parse
    |> result.map_error(fn(e) {
      string.inspect(e)
      |> snag.new
      |> snag.layer("failed to parse gleam.toml")
    })
  })
}

pub type Expectation {
  ExpectInt(Int)
  ExpectString(String)
}

fn toml_decode_expectation(
  toml: dict.Dict(String, tom.Toml),
  path: List(String),
) -> gleam.Result(Expectation, tom.GetError) {
  use data <- result.try(tom.get(toml, path))
  case data {
    tom.String(s) -> Ok(ExpectString(s))
    tom.Int(i) -> Ok(ExpectInt(i))
    _ ->
      Error(tom.WrongType(
        key: path,
        expected: "Int or String",
        got: "something else",
      ))
  }
}
