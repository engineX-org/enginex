# Style

The rules for Zig source in this repository. `zig build lint` enforces them on
every
Zig file except `third_party/`: the engine, the examples, the checks, the tools
and the
build scripts. A game that depends on the engine gets none of them.

`zig fmt` sets the layout, and `just lint` runs it. The rest is below.

## Allowing an exception

Put `// zlinter-disable-next-line <rule> - <reason>` above the line, or
`// zlinter-disable <rule> - <reason>` at the top of the file for the whole
file. The reason says
why the rule does not fit this code, not what the code does.

- The pull request workflow lists the disables a pull request adds in a table,
  with a link to each.
- `zig build lint` fails on a disable that suppresses nothing, so a disable goes
  when its cause does.
- When a rule does not fit, the code gets a disable with its reason. Do not
  rewrite working code to dodge a rule.
- Comments are for the contract of a public declaration and for a reason after
  `zlinter-disable`.
  The rest is code, named well.

## Rules that run

### Control flow

- `no_if_in_if_condition`: no `if` expression inside the condition of an `if`.
  Name the value first.
- `require_braces`: an `if`, `for` or `catch` body that spans lines has braces.
- `no_empty_block`: an empty block says nothing. A function that must do nothing
  carries a disable with its reason.
- `no_literal_only_bool_expression`: no condition made of literals, such as
  `true or x`.
- `switch_case_ordering`: `else` is the last prong of a switch.
- `require_exhaustive_enum_switch`: a switch over an enum names every tag, so a
  new tag is a compile error, not a silent `else`.

### Errors and memory

- `no_swallow_error`: no `catch {}`, `catch unreachable` or `else |_| {}`.
  Handle the error, return it, or stop with its name.
- `no_orelse_unreachable`: no `orelse unreachable`. Handle the missing value.
- `no_unsafe_undefined`: no `undefined` for a pointer, a scalar or a returned
  value. Give it a value, or restructure.
- `no_hidden_allocations`: no `std.heap.c_allocator` or `page_allocator` inside
  a function. Take an allocator, or use `fileio.alloc`.

### Calls and declarations

- `max_positional_args`: at most 5 positional arguments. Past that, the whole
  argument list becomes one anonymous struct, as below.
- `options_as_one_struct`: a function that takes options takes one anonymous
  struct parameter named `o` that holds every argument, with a default for each
  optional one. A method keeps its receiver first and takes `o` as its one other
  parameter. No `opt`, `opts` or `options` parameter, no field of that name
  inside `o`, and no separate named options type next to positional arguments.
  Parameters that must stay comptime (a `comptime` key, an `anytype`, a `type`)
  cannot join `o`; the function then carries a `zlinter-disable` with that
  reason.
  into an options struct passed as `.{ .name = value }`.
- `no_literal_args`: no `true` or `false` as an argument, because it says
  nothing
  at the call site. Put the flag in the options struct (`.{ .flag = true }`),
  use
  an enum with named tags, or split the function in two. A call into `std`, C or
  an `anytype` parameter takes a `zlinter-disable` with the reason.
- `no_redundant_comptime`: no `comptime` on a parameter of type `type`, which is
  always comptime.
- `no_deprecated`: no use of a declaration that `std` marks deprecated. Use its
  replacement.

For example:

```zig
pub fn create(o: struct {
    gpa: std.mem.Allocator,
    name: []const u8,
    parent: ?Entity = null,
}) !*Entity { ... o.gpa ... o.name ... }

const e = try create(.{ .gpa = gpa, .name = "door" });
```

On a hot path, `o` is passed by value like any argument; keep it small, and
check a change to a hot function against
the benchmarks of its area (`zig build bench-checks3d -Dcheck=...`, `ecs-bench`,
`boids-bench`, `nav2d-bench`).

### `init` returns a value, `create` returns a pointer

The lint rules `init_returns_value` and `create_returns_pointer` check this one;
the names follow the standard library. `init` builds a struct inside and returns
it. It does not take `*T` and fill `self.* = .{...}`. The same holds for a
name that starts with `init` and an upper-case letter, such as `initWith`. A
function that allocates and returns a pointer is `create` or `createWith`.

```zig
pub fn init(o: struct { gpa: Allocator, world: *ecs.World }) T {
    return .{ .gpa = o.gpa, .world = o.world };
}
```

`create` allocates: it takes the allocator in its argument struct, builds the
value in the region where it is needed and returns `!*T`. Use it for a type that
owns memory or must not move after it is built (it hands out its own address, or
a callback holds it). The type keeps the allocator, and `destroy` or `deinit`
frees it.

```zig
pub fn create(o: struct { gpa: Allocator, world: *ecs.World }) !*T {
    const self = try o.gpa.create(T);
    self.* = .{ .gpa = o.gpa, .world = o.world };
    return self;
}

pub fn destroy(self: *T) void {
    self.gpa.destroy(self);
}
```

`create_returns_pointer` accepts two shapes of `create`:

- It takes an `Allocator` or a `*Build` as a parameter or as a field of its
  argument struct, and returns a pointer, `*T` or `!*T`. `T` may be another
  type, as in `enginex.create(b)`, which returns `*Enginex`.
- It returns `void` and takes an argument struct with a `slot: *T` field of its
  own struct. `World.insertCreate` calls this one, to build a resource in the
  slot the world keeps for good.

Any other `create` is flagged. Rename a `create` that returns a value to `init`.

### No new `anytype`

Review checks this one. A new parameter is a concrete type, a `comptime T:
type`, or a typed struct. `anytype` stays only for a strong reason, such as the
argument tuple of a print-style formatter. A parameter that is already `anytype`
stays until someone has the time to type it.

### Where a function lives

Review checks this one; no lint rule can, because the linter does not know
types. Prefer encapsulation.

- A function that takes a struct (or one of its fields) as its first argument,
  or only serves that struct, is a method of that struct, not a free function
  next to it.
- A function that is about a struct's concept is a method or a static of that
  struct, even if it takes other arguments first or none: one that builds it,
  queries it, converts to or from it, or validates it. `Type.fn(...)` for a
  static.
- Leave a function free only when moving it costs performance or memory (a hot
  path that must not pass the struct by pointer, a function that would grow the
  struct), and say why in the pull request.
- An unused function is deleted.
- A function called from one place only to give a step a name stays inline,
  and so do a few lines repeated inside one function: each call is a jump the
  engine pays for. Repeated values can sit in a local tuple walked with
  `inline for`. Logic that several places share is a function, so it is
  written once.

### Names and layout

- `function_naming`: a function is `camelCase`, a function that returns a type
  is `TitleCase`, an argument is `snake_case`, an argument that is a type is
  `TitleCase`.
- `declaration_naming`: a `const` or `var` is `snake_case`, a type is
  `TitleCase`, a function is `camelCase`, and a function that returns a type is
  `TitleCase`. A struct with no fields is still a type and stays `TitleCase`, so
  a marker component keeps the name its scene files use. A name is at most 30
  characters long.
- `field_naming`: a struct, enum or union field is `snake_case`, a field that
  holds a function is `camelCase`, and a field name is at most 30 characters
  long.
- `file_naming`: a file is `snake_case.zig`, or `TitleCase.zig` when the file is
  itself a struct.
- `import_ordering`: a block of `@import` constants is sorted by name, public
  ones first.
- `build_zig_zon`: a `build.zig.zon` lists the `LICENSE` file in its `.paths`.

### State

- `no_global_vars`: no `var` at the top of a file or inside a struct. State
  belongs to what owns it. What a run owns is a field of `Gfx`, `Assets` or the
  run, which a game reaches through `ctx` and a system through `Gfx.of(w)` and
  `Assets.of(w)`. What a world owns is a world resource with an `of(w)`
  function. A `var` stays only when the state is the process's, such as the
  setup of a C library that has one per process, and then it carries a
  `zlinter-disable-next-line` with that reason.

### Leftovers

- `no_todo`: no `TODO` comments. Open an issue.
- `no_comment_out_code`: no commented-out code. Version control keeps it.

### The engine's own ways

- `no_debug_print`: no `std.debug.print`. Use `enginex.log` (`err`, `warn`,
  `info`, `debug`), or `enginex.log.out` for the result of a program.
- The `example_*` rules apply to `examples/` and the init templates. Each one
  fails on a way the engine has retired
  and names its replacement: `example_app_run`, `example_audio_slot`,
  `example_deferred_font`, `example_embed_file`,
  `example_flag_parser`, `example_fx`, `example_getenv`, `example_manual_draw`,
  `example_parallax_layer`,
  `example_pixel_pivot`, `example_plain_tween`, `example_real_time_clock`,
  `example_scene_order`,
  `example_scene_source`, `example_threads_zero`. See `lint/rules/` for each
  message.

## Checks beyond the linter

- `zig build lint` fails on a `zlinter-disable` that suppresses nothing.
- Configuring the build fails when a step runs a rendered check that
  `test-rendered` does not run. A step that
  stays out of it goes in `rendered_exceptions` in `enginex-build/test.zig`,
  with its reason.
- `just lint` and the `pre-commit` hook run `zig build lint -- --max-warnings
  0` when a Zig or ZON file changes. `just lint` also runs `zig fmt --check`,
  `shellcheck`, `actionlint`, the no-comments gate and the pull request message
  check.

## Not enforced yet

- `require_fmt`: `zig fmt` already checks layout.

## Adding a rule

See "Zig lint rules" in [CONTRIBUTING.md](CONTRIBUTING.md).
