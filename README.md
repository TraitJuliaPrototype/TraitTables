# TraitTables

A table shaped like a DataFrame, written with traits. A table holds named columns of any types that join the trait `Column`, in a `Vector{Column}`. This is the storage proposed for DataFrames itself: `Vector{Column}` in place of `Vector{AbstractVector}`, adoptable one function at a time behind DataFrames' API. TraitCSV reads into it, and TraitReport uses both.

## The package

- **`TableCore`** (`src/TableCore.jl`): the trait module, fully typed (`@enforce_fully_typed @trait_module`).
  - `@trait Column{T}`: `nrows(c)::Int`, `cell(c, i)::T`, with `T = eltype(Self)`.
  - Members: every `Vector`, by the family `@implement Column{T} Vector{T} where {T}`. A user's column type joins by its own membership (the tests' `Fill`); a reader's columns join through a subtrait (TraitCSV's `CSVColumn <: Column`).
  - `Table{S}`: names and columns, `Vector{Column}`, each column kept as it was added, and the schema `S` in the type: a struct of one row's fields. `Table{Any}` states none. The loops do not see `S`.
  - The table's functions: `emptytable`, `ncol`, `nrow`, `colnames`, `colindex`, `column`, `addcolumn!`, `rows`, `head`, `sortby`, `floats`, `ColSummary`, `summarize`, `describe`, `cellstring`.
  - `select` and `dropmissing` are beside it, in `src/TraitTables.jl`: the schema of their result is computed, which a signature cannot say.
- **`Schemas`** (`src/Schemas.jl`): the rules on a schema, plain functions from types to types that the compiler evaluates: what `select` and `dropmissing` make of it.
- **`TraitTables`** (`src/TraitTables.jl`): the ordinary layer. `table("x" => v, …)`, `t.x`, `t[:x]`, `t["x"]`, rows (`t[i]`, `t[mask, :]`, iteration), `schema(t)` and `@schema Visit t` (`src/schema.jl`), `size`, printing, `summary_text`, `floats(t, name; skipmissing)`, `numericnames(t)`.

**The schema of a table read to look at it.** At the prompt `@schema Visit t` defines the struct and shows it.
- A field stated beside the table is as stated: `@schema Visit t hour::Option{Int}`.
- `@schema Visit t1 t2` gives the schema that fits all the tables.
- A program built from the session holds the struct, and does not read the files the tables came from.
- In a file or a package the macro raises an error that shows the struct to write in its place. `schema(t, :Visit)` prints it too.

**A table that states its schema** (`TraitCSV.read(path, Visit)` gives one):

| Written | Its type |
|---|---|
| `t.conc`, `t[:conc]` | the field's: `Vector{Option{Float64}}` |
| `t["conc"]` | not known: a string is a name found when the program runs |
| `t[i]`, `for row in t` | `Visit` |
| `t[t.group .== "low", :]`, `sortby(t, :hour)` | `Table{Visit}` |
| `dropmissing(t, :conc)`, `dropmissing(t)` | the schema with `conc::Float64`, as a `NamedTuple` |
| `select(t, :conc, :hour)` | the schema of these two fields |

A table with a schema takes no new column (`addcolumn!`): its type says which it has.

**Missing cells.** A cell that may be missing is an `Option{T}`, Base's type for that: one type, so a column of them is a member like any `Vector`.

```julia
x = t.conc[1]                      # an Option{Float64}
x[]                                # its value; an error where it is missing
ismissing(x), coalesce(x, 0.0)     # is it missing; its value, or 0.0
x == 0.5, x != 0.5                 # a Bool: a missing cell differs from every value, so `!=` is true for it
x > 1                              # an Option{Bool}, missing where `x` is
t[coalesce.(t.conc .> 1, false), :]    # the rows above 1; without the `coalesce`, an error where a cell is missing
t[.!ismissing.(t.conc), :]         # the rows with a cell; `dropmissing(t, :conc)` also says so in the type
map.(log, t.conc)                  # there is no arithmetic on an `Option`: `map` applies a function where there is a value
sum(skipmissing(t.conc))           # the values there are
```

- **In and out.** `table("conc" => v)` with a `Vector{Union{Missing, Float64}}` makes a column of `Option{Float64}`. `DataFrame(t)`, `CSV.write` and every reader by Tables.jl get a `Vector{Union{Missing, Float64}}` back (`ext/`), and so does `TraitTables.plaincolumns(t)`.
- **A single column given to plain code is yours to convert:** `coalesce.(t.conc, missing)`. `DataFrame(conc = t.conc)` keeps the `Option`s, and there `dropmissing` drops no row and says nothing: plain code asks a column's type whether a cell may be missing, and `Option{Float64}` is not a union with `Missing`.
- **`x === missing` is `false` for an `Option`:** ask `ismissing(x)`.

Summaries count missing cells and leave them out. `floats(t, name)` refuses a missing cell with a message that names the fix (`skipmissing = true`).

**The baseline without traits** is `../TraitReport/PlainTables`, with the same features but the schema.

## How it uses the design

- `Column` erases nothing by default (no `@default_dynamic`). A new schema compiles nothing in the table's own loops; each column's code (summaries, row selection, sorting, conversion to `Float64`) is compiled per column type.
- The loops hand each column over as the wrapper, `compiled_for(c)`, where they want the column's own code (`rows`, `sortby`, `describe`, `floats`). In a session the wrapper is made for the column's type, and the call runs code compiled for it. In a trimmed build the wrapper's constructor branches over the column types the program uses; a plain call there would run one copy at `Column`, where the cells are known only as `Any`. The build does not yet carry the branches on to the call that takes the wrapper where the program has more than three column types: the design repository's open issue 242.
- `eltype` of the wrapper is its column's, so a new column made from it (`take`, the rows of `sortby`) has the column's cell type: a `Vector{Float64}` column stays one. The table keeps its columns as they were added; no box is made.
- The tests check that the user's own column type gets its own compiled instances of the table's column code, at `Compiled{Fill}` (`test/runtests.jl`).

## Running

From the workspace root:

```sh
source env.sh
julia-next/julia --project=TraitTables -e 'using Pkg; Pkg.test()'
```

## Results

The current numbers, each against plain Julia or Python, are in the design repository's `writeup/design/evidence.md`. The suites' last results are in its `writeup/state.md` §3.

- Tests: `julia --project=. -e 'using Pkg; Pkg.test()'` on `julia-unified`: 24 pass (2026-11-08, `unified` f90d152208; `experiments/implementation/stack/logs/w104-slice1-TraitTables.log`).
- Tests on `julia-next`: 26 pass in 3 testsets (2026-11-18, `next` 02139b2168, TraitWorld 3e64ede; `experiments/implementation/w156/logs/after-tables.log`).

## The design

- The design: the design repository's `writeup/reference/` (traits, facts, compiler, lowering).
- The lessons of the ports: `writeup/intro/porting.md`.
