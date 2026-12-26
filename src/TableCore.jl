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
#     type (traits §7.4, §7.6), in a session and in a closed build.
# This is the storage proposed for DataFrames itself, `Vector{Column}` in place of
# `Vector{AbstractVector}`.
module TableCore
using TraitWorld
@enforce_fully_typed @trait_module
export Column, nrows, cell, Table, emptytable, ncol, nrow, colnames, colindex, column, addcolumn!, columnsof,
       rows, head, sortby, floats, ColSummary, summarize, describe, cellstring, celltypetext, typetext, samename
public pick, takecomplete              # the columns of a selection and of a filter: their tables are made where the schema is known (TraitTables)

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

emptytable()::Table{Any} = Table(String[], Column[])
"The table's columns, as they are stored. (`t.conc` is the column `conc`, so the fields are read here.)"
Base.@nospecializeinfer columnsof(@nospecialize(t::Table))::Vector{Column} = getfield(t, :cols)
Base.@nospecializeinfer namesof(@nospecialize(t::Table))::Vector{String} = getfield(t, :names)
Base.@nospecializeinfer ncol(@nospecialize(t::Table))::Int = length(columnsof(t))
Base.@nospecializeinfer function nrow(@nospecialize(t::Table))::Int
    cols = columnsof(t)
    return isempty(cols) ? 0 : nrows(cols[1])               # one dispatch, on the first column
end
Base.@nospecializeinfer colnames(@nospecialize(t::Table))::Vector{String} = copy(namesof(t))
"""
Whether a column's name in a file and a name in a program are one. Julia's parser writes some characters of a name
another way (the micro sign `µ` as the letter `μ`, an accent as one character), in `var"conc (µg/L)"` too, so a
name that differs only so is the column's.
"""
samename(column::String, name::String)::Bool = column == name || asparsed(column) == asparsed(name)
asparsed(s::String)::String = Base.Unicode.normalize(map(c -> Char(get(Base.Unicode._julia_charmap, UInt32(c), UInt32(c))), s), :NFC)

nocolumn(names::Vector{String}, name::String) = throw(ArgumentError("no column \"$name\"; the columns are $(join(names, ", "))"))
function colindex(names::Vector{String}, name::String)::Int
    k = findfirst(==(name), names)
    k === nothing && (k = findfirst(n -> samename(n, name), names))
    return k === nothing ? nocolumn(names, name) : k
end
Base.@nospecializeinfer colindex(@nospecialize(t::Table), name::String)::Int = colindex(namesof(t), name)
Base.@nospecializeinfer column(@nospecialize(t::Table), name::String)::Column = columnsof(t)[colindex(t, name)]

"Add column `c`, of any member type, under `name`. The column is kept as it is, not copied. The table states no schema."
function addcolumn!(t::Table{Any}, name::String, c::Column)::Table{Any}
    names, cols = namesof(t), columnsof(t)
    name in names && throw(ArgumentError("a column \"$name\" exists already"))
    isempty(cols) || nrows(c) == nrow(t) ||
        throw(DimensionMismatch("column \"$name\" has $(nrows(c)) rows, the table $(nrow(t))"))
    push!(names, name)
    push!(cols, c)
    return t
end

# --- a selection ------------------------------------------------------------------------------------

"The columns `names`, in that order; the columns are shared, not copied."
function pick(have::Vector{String}, cols::Vector{Column}, names::Vector{String})::Vector{Column}
    return Column[cols[colindex(have, n)] for n in names]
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
function takerows(cols::Vector{Column}, idx::Vector{Int})::Vector{Column}
    out = Column[]
    for c in cols
        push!(out, take(compiled_for(c), idx))           # the column's own code: the wrapper
    end
    return out
end
"The rows `idx`, in that order, as a new table of the same schema."
(rows(t::Table{S}, idx::Vector{Int})::Table{S}) where {S} = Table{S}(colnames(t), takerows(columnsof(t), idx))
(head(t::Table{S}, n::Int)::Table{S}) where {S} = rows(t, collect(1:min(n, nrow(t))))

# A cell that may be missing is an `Option{T}`. `complete` alone takes the values out: a summary, and the numbers of a
# column, are made from the column of the cells that are there.
"The cells of a column as values, each of them there: of `Option{T}` cells a column of `T`."
(values(v::Vector{Option{T}})::Column) where {T} = T[x[] for x in v]
values(v::Vector)::Column = v
"The cells `idx` of a column, each of them there, as a column of values."
complete(c::Column, idx::Vector{Int})::Column = values(take(c, idx))
"The column of the cells that are there; the column itself where its type says that all are."
function complete(c::Column)::Column
    n = count(i -> !ismissing(cell(c, i)), 1:nrows(c))
    n == nrows(c) && !(eltype(c) <: Option) && return c
    v, k = Vector{eltype(c)}(undef, n), 0
    for i in 1:nrows(c)
        ismissing(cell(c, i)) || (v[k += 1] = cell(c, i))
    end
    return values(v)
end
"The first row without a cell, 0 where there is none."
function firstmissing(c::Column)::Int
    for i in 1:nrows(c)
        ismissing(cell(c, i)) && return i
    end
    return 0
end
"Clears `keep` where the column's cell is missing."
function markmissing!(keep::Vector{Bool}, c::Column)::Nothing
    for i in eachindex(keep)
        ismissing(cell(c, i)) && (keep[i] = false)
    end
    return nothing
end
"Adds the rows `idx` of a column that has no missing cell there: the new column's type says so."
addcomplete!(out::Vector{Column}, c::Column, idx::Vector{Int})::Nothing = (push!(out, complete(c, idx)); nothing)
"The columns without the rows where one of the columns `which` has a missing cell; those columns' new types say so."
function takecomplete(cols::Vector{Column}, which::Vector{Int}, n::Int)::Vector{Column}
    keep = fill(true, n)
    for k in which
        markmissing!(keep, compiled_for(cols[k]))
    end
    idx = findall(keep)
    out = Column[]
    for k in eachindex(cols)
        c = compiled_for(cols[k])
        k in which ? addcomplete!(out, c, idx) : push!(out, take(c, idx))
    end
    return out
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
(sortby(t::Table{S}, name::String)::Table{S}) where {S} = rows(t, sortperm_col(compiled_for(column(t, name)))::Vector{Int})

# --- numbers and summaries ------------------------------------------------------------------------

"""
A column of numbers as `Float64`s, for plotting and statistics. A missing cell is an error, or
left out when `skip` is true.
"""
function floats(c::Column, skip::Bool)::Vector{Float64}
    i = skip ? 0 : firstmissing(c)
    i > 0 && throw(ArgumentError("cell $i is missing: pass skipmissing = true to leave missing cells out"))
    return numbers(compiled_for(Column[complete(c)][1]))
end
function numbers(c::Column)::Vector{Float64}
    v = Vector{Float64}(undef, nrows(c))
    for i in eachindex(v)
        x = cell(c, i)
        x isa Floatable || throw(ArgumentError("cell $i is no number with a Float64"))
        v[i] = Float64(x)
    end
    return v
end
floats(c::Column)::Vector{Float64} = floats(c, false)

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

# (`c` is the column of the cells that are there; the table's has `n` rows)
function numsummary(c::Column, name::String, n::Int, T::String)::ColSummary
    s = 0.0
    lo, hi = Inf, -Inf
    k = nrows(c)
    for i in 1:k
        x = cell(c, i)
        x isa Floatable || continue                    # (each is: the caller asked)
        v = Float64(x)
        s += v
        lo = min(lo, v)
        hi = max(hi, v)
    end
    m = s / k
    q = 0.0
    for i in 1:k
        x = cell(c, i)
        x isa Floatable || continue
        q += (Float64(x) - m)^2
    end
    return ColSummary(name, T, n, true, m, k > 1 ? sqrt(q / (k - 1)) : NaN, lo, hi, s, 0, n - k)
end
function othersummary(c::Column{E}, name::String, n::Int, T::String)::ColSummary where {E}
    seen = Set{E}()                    # typed by the column's cells: nothing here is known only at run time
    for i in 1:nrows(c)
        push!(seen, cell(c, i))
    end
    return ColSummary(name, T, n, false, NaN, NaN, NaN, NaN, NaN, length(seen), n - nrows(c))
end
"Whether each cell has a `Float64`: a mixed column is no column of numbers."
function allnumbers(c::Column)::Bool
    for i in 1:nrows(c)
        cell(c, i) isa Floatable || return false
    end
    return true
end

"A column's summary, compiled per column type (`describe` hands it the wrapper): made from the cells that are there."
summarize(c::Column, name::String)::ColSummary = summaryof(compiled_for(Column[complete(c)][1]), name, nrows(c))
"""
The summary of a column whose cells `c`, of the table's `n`, are all there. The cell type is named from the cells: the
first cell's type, as `Option{…}` when some are missing.
"""
function summaryof(c::Column, name::String, n::Int)::ColSummary
    nrows(c) == 0 && return ColSummary(name, n == 0 ? "" : "Missing", n, false, NaN, NaN, NaN, NaN, NaN, 0, n)
    x = cell(c, 1)
    T = nrows(c) < n ? "Option{" * string(typeof(x)) * "}" : string(typeof(x))
    return allnumbers(c) ? numsummary(c, name, n, T) : othersummary(c, name, n, T)
end

"Every column's summary (one dispatch per column), each compiled for its column's type."
Base.@nospecializeinfer function describe(@nospecialize(t::Table))::Vector{ColSummary}
    names, cols = namesof(t), columnsof(t)
    out = ColSummary[]
    for k in eachindex(cols)
        push!(out, summarize(compiled_for(cols[k]), names[k]))
    end
    return out
end

"A type as a program writes it: `Int` for `Int64`."
function typetext(@nospecialize(T::Type))::String
    gaps = T isa DataType && T <: Option
    S = gaps ? T.parameters[1] : T
    text = S === Int ? "Int" : S isa DataType && isempty(S.parameters) ? String(nameof(S)) : String(string(S))
    return gaps ? string("Option{", text, "}") : text
end
"A column's cell type, as a program writes it."
celltypetext(c::Column)::String = typetext(eltype(c))

"A cell as text, for printing (a `String`: `string` of an InlineStrings cell is that cell's own type)."
cellstring(c::Column, i::Int)::String = String(string(cell(c, i)))
"What a printed table shows of a column: its cells' type, and its first `n` cells. A loop over columns hands each over as
`compiled_for(c)`: a cell prints by its own type."
celltexts(c::Column, n::Int)::Vector{String} = String[i == 0 ? celltypetext(c) : cellstring(c, i) for i in 0:n]

end
