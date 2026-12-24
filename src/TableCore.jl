# TableCore: the trait module. A table is named columns of any types that join `Column`:
#   - `Column{T}`: what table code reads from a column; `T` is its cell type. Every `Vector` is a
#     member by a family; a reader's own column type joins by a subtrait (TraitCSV's `CSVColumn`).
#   - `Table{S}`: names and columns, `Vector{Column}`, and the schema `S`, a struct type: one row's
#     fields. `S` says what a column's type is (`t.conc::Vector{fieldtype(S, :conc)}`) and nothing
#     about how the table is stored. `Table{Any}` states no schema: its columns are known as `Column`.
#   - A new schema compiles nothing in the table's own loops: they take the names and the columns, or
#     the table `@nospecialize`d, so `S` is no part of what they are compiled for. What is compiled per
#     schema is the access: a column by its name, a row, the table made of a loop's result.
#   - Each column's code (summaries, row selection, sorting) is compiled per column type: a loop
#     hands each column over as the wrapper `compiled_for(c)`, whose code is compiled for the column's
#     type (traits §7.4, §7.6), in a session and in a closed build. `Column` erases nothing by default.
# This is the storage proposed for DataFrames itself, `Vector{Column}` in place of
# `Vector{AbstractVector}`.
module TableCore
using TraitWorld
@trait_module
export Column, nrows, cell, Table, emptytable, ncol, nrow, colnames, colindex, column, addcolumn!, columnsof,
       select, rows, head, sortby, floats, ColSummary, summarize, describe, cellstring, celltypetext, typetext, samename, dropmissing, selected, present

# --- the trait --------------------------------------------------------------------------------

"A column: its number of rows and its cells by index; `T` is the cell type."
@trait Column{T} begin
    T = eltype(Self)
    nrows(c::Column)::Int
    cell(c::Column{T}, i::Int)::T
end
@implement Column{T} Vector{T} where {T} begin
    nrows(c) = length(c)
    cell(c, i) = c[i]
end

# --- the table ----------------------------------------------------------------------------------

"""
    Table{S}

Named columns of equal length, each of any type that joins `Column`. `S` is the schema: a struct type whose
fields are the columns, in order, a field of type `T` stored as a `Vector{T}`. `Table{Any}` states no schema.
"""
struct Table{S}
    names::Vector{String}
    cols::Vector{Column}
end
Table(names::Vector{String}, cols::Vector{Column}) = Table{Any}(names, cols)

emptytable() = Table(String[], Column[])
"The table's columns, as they are stored. (`t.conc` is the column `conc`, so the fields are read here.)"
Base.@nospecializeinfer columnsof(@nospecialize(t::Table)) = getfield(t, :cols)::Vector{Column}
Base.@nospecializeinfer namesof(@nospecialize(t::Table)) = getfield(t, :names)::Vector{String}
Base.@nospecializeinfer ncol(@nospecialize(t::Table)) = length(columnsof(t))
Base.@nospecializeinfer function nrow(@nospecialize(t::Table))
    cols = columnsof(t)
    return isempty(cols) ? 0 : nrows(cols[1])               # one dispatch, on the first column
end
Base.@nospecializeinfer colnames(@nospecialize(t::Table)) = copy(namesof(t))
"""
Whether a column's name in a file and a name in a program are one. Julia's parser writes some characters of a name
another way (the micro sign `µ` as the letter `μ`, an accent as one character), in `var"conc (µg/L)"` too, so a
name that differs only so is the column's.
"""
samename(column::String, name::String) = column == name || asparsed(column) == asparsed(name)
asparsed(s::String) = Base.Unicode.normalize(map(c -> Char(get(Base.Unicode._julia_charmap, UInt32(c), UInt32(c))), s), :NFC)

nocolumn(names::Vector{String}, name::String) = throw(ArgumentError("no column \"$name\"; the columns are $(join(names, ", "))"))
function colindex(names::Vector{String}, name::String)
    k = findfirst(==(name), names)
    k === nothing && (k = findfirst(n -> samename(n, name), names))
    return k === nothing ? nocolumn(names, name) : k
end
Base.@nospecializeinfer colindex(@nospecialize(t::Table), name::String) = colindex(namesof(t), name)
Base.@nospecializeinfer column(@nospecialize(t::Table), name::String) = columnsof(t)[colindex(t, name)]

"Add column `c`, of any member type, under `name`. The column is kept as it is, not copied. The table states no schema."
function addcolumn!(t::Table{Any}, name::String, c::Column)
    names, cols = namesof(t), columnsof(t)
    name in names && throw(ArgumentError("a column \"$name\" exists already"))
    isempty(cols) || nrows(c) == nrow(t) ||
        throw(DimensionMismatch("column \"$name\" has $(nrows(c)) rows, the table $(nrow(t))"))
    push!(names, name)
    push!(cols, c)
    return t
end

# --- rules on the schema: what a selection and a filter say about it --------------------------------
#
# Each takes a schema and names and gives the schema of the result: a `NamedTuple` type, or `S` itself where
# nothing changes. Functions of types and names alone, so the compiler runs them (`:foldable`): where the names
# are written in the code, the result's type is known in a session and in a build.

"The schema `S` with the fields `names`, in that order."
Base.@assume_effects :foldable function selected(::Type{S}, names::Tuple{Vararg{Symbol}}) where {S}
    S === Any && return Any
    names === fieldnames(S) && return S
    Ts = Any[]
    for n in names
        push!(Ts, fieldtype(S, n))
    end
    return NamedTuple{names, Tuple{Ts...}}
end
"The schema `S` where the fields `names` hold no missing cell; without names, no field does."
Base.@assume_effects :foldable function present(::Type{S}, names::Tuple{Vararg{Symbol}}) where {S}
    S === Any && return Any
    Ts = Any[]
    changed = false
    for n in fieldnames(S)
        T = fieldtype(S, n)
        P = isempty(names) || n in names ? Base.nonmissingtype(T) : T
        changed |= P !== T
        push!(Ts, P)
    end
    return changed ? NamedTuple{fieldnames(S), Tuple{Ts...}} : S
end

"The columns `names`, in that order; the columns are shared, not copied."
function pick(have::Vector{String}, cols::Vector{Column}, names::Vector{String})
    return Column[cols[colindex(have, n)] for n in names]
end
"The columns `names`, in that order, as a table; the columns are shared, not copied."
Base.@constprop :aggressive function select(t::Table{S}, names::Symbol...) where {S}
    want = String[String(n) for n in names]
    cols = pick(namesof(t), columnsof(t), want)              # a name that is no column is refused here
    return Table{selected(S, names)}(want, cols)
end

# --- row selection: code per column type builds the new column -----------------------------------

"Cells `idx` of a column, as a new column of the same cell type (a `Vector`)."
function take(c::Column, idx::Vector{Int})
    v = Vector{eltype(c)}(undef, length(idx))
    for k in eachindex(idx)
        v[k] = cell(c, idx[k])
    end
    return v
end

"The rows `idx` of every column, in that order, as new columns."
function takerows(cols::Vector{Column}, idx::Vector{Int})
    out = Column[]
    for c in cols
        push!(out, take(compiled_for(c), idx))           # the column's own code: the wrapper
    end
    return out
end
"The rows `idx`, in that order, as a new table of the same schema."
rows(t::Table{S}, idx::Vector{Int}) where {S} = Table{S}(colnames(t), takerows(columnsof(t), idx))
head(t::Table, n::Int) = rows(t, collect(1:min(n, nrow(t))))

"Cells `idx` of a column, none of them missing, as a new column whose cell type says so."
function takepresent(c::Column, idx::Vector{Int})
    T = Base.nonmissingtype(eltype(c))
    v = Vector{T}(undef, length(idx))
    for k in eachindex(idx)
        v[k] = cell(c, idx[k])::T
    end
    return v
end
"Clears `keep` where the column's cell is missing."
function markmissing!(keep::Vector{Bool}, c::Column)
    for i in eachindex(keep)
        cell(c, i) === missing && (keep[i] = false)
    end
    return nothing
end
"The columns without the rows where one of the columns `which` has a missing cell; those columns' new types say so."
function takecomplete(cols::Vector{Column}, which::Vector{Int}, n::Int)
    keep = fill(true, n)
    for k in which
        markmissing!(keep, compiled_for(cols[k]))
    end
    idx = findall(keep)
    out = Column[]
    for k in eachindex(cols)
        c = compiled_for(cols[k])
        push!(out, k in which ? takepresent(c, idx) : take(c, idx))
    end
    return out
end
"""
    dropmissing(t, :conc, …)
    dropmissing(t)

The rows of `t` that have a cell in each of the columns named (in every column, without names). The result's type
says so: a column of `Union{Missing, Float64}` is one of `Float64` in it.
"""
Base.@constprop :aggressive function dropmissing(t::Table{S}, names::Symbol...) where {S}
    which = isempty(names) ? collect(1:ncol(t)) : Int[colindex(t, String(n)) for n in names]
    return Table{present(S, names)}(colnames(t), takecomplete(columnsof(t), which, nrow(t)))
end

"The permutation that sorts a column."
function sortperm_col(c::Column)
    v = Vector{eltype(c)}(undef, nrows(c))
    for i in eachindex(v)
        v[i] = cell(c, i)
    end
    return sortperm(v)
end
"The table sorted by column `name`."
sortby(t::Table, name::String) = rows(t, sortperm_col(compiled_for(column(t, name)))::Vector{Int})

# --- numbers and summaries ------------------------------------------------------------------------

"""
A column of numbers as `Float64`s, for plotting and statistics. A missing cell is an error, or
left out when `skip` is true.
"""
function floats(c::Column, skip::Bool)
    n = nrows(c)
    v = Float64[]
    sizehint!(v, n)
    for i in 1:n
        x = cell(c, i)
        if x === missing
            skip && continue
            throw(ArgumentError("cell $i is missing: pass skipmissing = true to leave missing cells out"))
        end
        push!(v, Float64(x))
    end
    return v
end
floats(c::Column) = floats(c, false)

"""
A column's summary: for numbers, mean, sample standard deviation, min, max and sum; otherwise the
number of distinct cells. Missing cells are counted and left out.
"""
struct ColSummary
    name::String
    eltype::String
    n::Int
    numeric::Bool
    mean::Float64
    std::Float64
    min::Float64
    max::Float64
    sum::Float64
    ndistinct::Int
    nmissing::Int
end

function numsummary(c::Column, name::String, n::Int, nmiss::Int, T::String)
    s = 0.0
    lo, hi = Inf, -Inf
    for i in 1:n
        x = cell(c, i)
        x === missing && continue
        v = Float64(x)
        s += v
        lo = min(lo, v)
        hi = max(hi, v)
    end
    k = n - nmiss
    m = s / k
    q = 0.0
    for i in 1:n
        x = cell(c, i)
        x === missing && continue
        q += (Float64(x) - m)^2
    end
    return ColSummary(name, T, n, true, m, k > 1 ? sqrt(q / (k - 1)) : NaN, lo, hi, s, 0, nmiss)
end
function othersummary(c::Column{E}, name::String, n::Int, nmiss::Int, T::String) where {E}
    seen = Set{E}()                    # typed by the column's cells: nothing here is known only at run time
    for i in 1:n
        x = cell(c, i)
        x === missing || push!(seen, x)
    end
    return ColSummary(name, T, n, false, NaN, NaN, NaN, NaN, NaN, length(seen), nmiss)
end

"""
A column's summary, compiled per column type (`describe` hands it the wrapper). The cell type is named from
the cells: the first cell's type, as `Union{Missing, …}` when some cells are missing.
"""
function summarize(c::Column, name::String)
    n = nrows(c)
    n == 0 && return ColSummary(name, "", 0, false, NaN, NaN, NaN, NaN, NaN, 0, 0)
    nmiss = 0
    first = 0
    for i in 1:n
        if cell(c, i) === missing
            nmiss += 1
        elseif first == 0
            first = i
        end
    end
    first == 0 && return ColSummary(name, "Missing", n, false, NaN, NaN, NaN, NaN, NaN, 0, nmiss)
    x = cell(c, first)
    T = nmiss > 0 ? "Union{Missing, " * string(typeof(x)) * "}" : string(typeof(x))
    return x isa Real ? numsummary(c, name, n, nmiss, T) : othersummary(c, name, n, nmiss, T)
end

"Every column's summary (one dispatch per column), each compiled for its column's type."
Base.@nospecializeinfer function describe(@nospecialize(t::Table))
    names, cols = namesof(t), columnsof(t)
    out = ColSummary[]
    for k in eachindex(cols)
        push!(out, summarize(compiled_for(cols[k]), names[k])::ColSummary)
    end
    return out
end

"A type as a program writes it: `Int` for `Int64`."
typetext(@nospecialize(T::Type)) =
    T === Int ? "Int" : T === Missing ? "Missing" :
    Missing <: T && T isa Union ? string("Union{Missing, ", typetext(Base.nonmissingtype(T)), "}") :
    T isa DataType && isempty(T.parameters) ? String(nameof(T)) : string(T)
"A column's cell type, as a program writes it."
celltypetext(c::Column) = typetext(eltype(c))

"A cell as text, for printing (a `String`: `string` of an InlineStrings cell is that cell's own type)."
cellstring(c::Column, i::Int) = String(string(cell(c, i)))

end
