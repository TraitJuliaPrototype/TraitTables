"""
    TraitTables

A DataFrame-shaped table written with traits (`TableCore`): named columns kept as
`Vector{Column}`, so that a new schema compiles nothing in the table's own loops, while each
column's code runs compiled per column type. This module is the ordinary layer: building tables
from vectors, columns and rows by index, printing.

A table may state its schema, a struct of one row's fields: `Table{Visit}`. Then `t.conc` has the type the
struct says, `t[i]` and iteration give a `Visit`, and `dropmissing` and `select` give a table whose schema follows
from `t`'s by a rule. `Table{Any}` states none. At the prompt `@schema Visit t` defines the struct from a table read to
look at it; `schema(t)` prints it.
"""
module TraitTables
using TraitWorld

include("Schemas.jl")
include("TableCore.jl")
using .TableCore
export Table, Column, nrows, cell, ncol, nrow, colnames, column, addcolumn!, select, rows, head, sortby,
       floats, ColSummary, describe, summary_text, numericnames, dropmissing, schema, @schema, Option

"""
A table from `name => vector` pairs. The vectors are kept, not copied; one of `Union{Missing, T}` cells becomes a column of
`Option{T}` cells.
"""
function table(pairs::Pair...)
    t = TableCore.emptytable()
    for (name, v) in pairs
        TableCore.addcolumn!(t, String(name), v)
    end
    return t
end
TableCore.Table(pairs::Pair...) = table(pairs...)
# the border: plain code's union of cells becomes the cells of one type that the table's code takes
TableCore.addcolumn!(t::Table{Any}, name::String, v::Vector{>:Missing}) =
    invoke(addcolumn!, Tuple{Table{Any}, String, Column}, t, name, _optional(v))
_optional(v::Vector{T}) where {T} = T === Any || T === Missing ? v : convert(Vector{Option{Base.nonmissingtype(T)}}, v)
"""
    plaincolumns(t)

The table's columns as plain Julia code takes them, by name: a column of `Option{T}` cells as a `Vector{Union{Missing, T}}`,
any other as it is. `DataFrame(t)`, and every package that reads by Tables.jl, get these.
"""
plaincolumns(t::Table) = NamedTuple{propertynames(t)}(Tuple(Any[_plain(c) for c in TableCore.columnsof(t)]))
_plain(c::AbstractVector) = c
_plain(c::AbstractVector{Option{T}}) where {T} = Union{Missing,T}[coalesce(x, missing) for x in c]
_plain(c::Column) = [cell(c, i) for i in 1:nrows(c)]           # a column type of a user's own
public plaincolumns

# --- columns by name ----------------------------------------------------------------------------------
#
# The access is what is compiled per schema: a field's place and type are the struct's, known where the name is.

"""
    t.conc
    t[:conc], t["conc"]

The column of that name. Where the table states its schema, the type of `t.conc` and `t[:conc]` is known: a field
`conc::Float64` is a `Vector{Float64}`. A string is a name found when the program runs, so `t["conc"]` is a column
of any type.
"""
Base.@constprop :aggressive @inline function Base.getproperty(t::Table{S}, name::Symbol) where {S}
    S === Any && return TableCore.column(t, String(name))
    k = Base.fieldindex(S, name, false)
    k == 0 && Schemas.nocolumn(S, name)
    return TableCore.columnsof(t)[k]::Vector{fieldtype(S, k)}
end
Base.@constprop :aggressive @inline Base.getindex(t::Table, name::Symbol) = getproperty(t, name)
Base.getindex(t::Table, name::AbstractString) = TableCore.column(t, String(name))      # a name of run time
Base.propertynames(t::Table) = Tuple(Symbol.(TableCore.colnames(t)))
Base.size(t::Table) = (TableCore.nrow(t), TableCore.ncol(t))
Base.size(t::Table, d::Integer) = d <= 2 ? size(t)[d] : 1

# --- a selection and a filter -------------------------------------------------------------------------
#
# The schema of the result is computed from the table's (`Schemas`). A signature cannot say that, so these two are not in
# the checked module: like `t.conc`, they give the schema's type to what its code returns.

"The columns named, in that order: `select(t, :group, :conc)`. The columns are shared, not copied."
Base.@constprop :aggressive function select(t::Table{S}, names::Symbol...) where {S}
    R = Schemas.selected(S, names)                           # a name that is no column is refused here, or by `pick`
    want = String[String(n) for n in names]
    return Table{R}(want, TableCore.pick(TableCore.namesof(t), TableCore.columnsof(t), want))
end
select(t::Table, names::AbstractString...) = select(t, Symbol.(names)...)
"""
    dropmissing(t, :conc, …)
    dropmissing(t)

The rows of `t` that have a cell in each of the columns named (in every column, without names). The result's type
says so: a column of `Option{Float64}` is one of `Float64` in it.
"""
Base.@constprop :aggressive function dropmissing(t::Table{S}, names::Symbol...) where {S}
    R = Schemas.present(S, names)
    which = isempty(names) ? collect(1:ncol(t)) : Int[TableCore.colindex(t, String(n)) for n in names]
    return Table{R}(colnames(t), TableCore.takecomplete(TableCore.columnsof(t), which, nrow(t)))
end

"The table sorted by a column: `sortby(t, :hour)`."
Base.@constprop :aggressive TableCore.sortby(t::Table{S}, name::Symbol) where {S} = TableCore.sortby(t, String(Schemas.named(S, name)))

# --- rows ---------------------------------------------------------------------------------------------

"The columns of a table at the types its schema says, as a tuple."
@inline function _columns(t::Table{S}) where {S}
    cols = TableCore.columnsof(t)
    return ntuple(k -> cols[k]::Vector{fieldtype(S, k)}, Val(fieldcount(S)))
end
@inline _row(::Type{S}, cells::Tuple) where {S} = S(cells...)
@inline _row(::Type{S}, cells::Tuple) where {S<:NamedTuple} = S(cells)
# without a schema: the names and types of the cells there are
_row(t::Table{Any}, i::Int) =
    NamedTuple{Tuple(Symbol.(TableCore.colnames(t)))}(Tuple(Any[cell(c, i) for c in TableCore.columnsof(t)]))

"""
    t[i]
    t[rows, :]

Row `i`, a value of the schema (a `Visit`); the rows of a mask (`t.group .== "low"`) or of a list of row numbers, a
table of the same schema.
"""
@inline Base.getindex(t::Table{S}, i::Integer) where {S} = (cs = _columns(t); _row(S, map(c -> c[i], cs)))
Base.getindex(t::Table{Any}, i::Integer) = _row(t, Int(i))
Base.getindex(t::Table, i::Integer, ::Colon) = t[i]
Base.getindex(t::Table, which::AbstractVector, ::Colon) = TableCore.rows(t, _rownumbers(which, TableCore.nrow(t)))
Base.getindex(t::Table, which::AbstractVector) = t[which, :]
_rownumbers(which::AbstractVector{<:Integer}, n::Int) = Vector{Int}(which)
_rownumbers(mask::AbstractVector{Bool}, n::Int) = length(mask) == n ? findall(mask) :
    throw(DimensionMismatch("a mask of $(length(mask)) values for a table of $n rows"))
_rownumbers(mask::Union{AbstractVector{Option{Bool}}, AbstractVector{Union{Missing,Bool}}}, n::Int) = any(ismissing, mask) ?
    throw(ArgumentError("the mask has missing values: drop the rows first (dropmissing), or say what a missing value means (coalesce.(mask, false))")) :
    _rownumbers(coalesce.(mask, false), n)

Base.length(t::Table) = TableCore.nrow(t)
Base.eltype(::Type{Table{S}}) where {S} = S
Base.firstindex(t::Table) = 1
Base.lastindex(t::Table) = length(t)
Base.keys(t::Table) = Base.OneTo(length(t))
@inline Base.iterate(t::Table) = iterate(t, (_columns(t), 1))
@inline Base.iterate(t::Table{S}, (cs, i)::Tuple{Tuple,Int}) where {S} =
    i > length(t) ? nothing : (_row(S, map(c -> c[i], cs)), (cs, i + 1))
Base.iterate(t::Table{Any}, i::Int = 1) = i > length(t) ? nothing : (_row(t, i), i + 1)

# --- printing -----------------------------------------------------------------------------------------

"The schema's name, where it is a struct's."
_schemaname(::Type{Table{S}}) where {S} = S === Any || S <: NamedTuple ? "" : string("{", nameof(S), "}")
Base.show(io::IO, mime::MIME"text/plain", t::Table) = _show(io, _schemaname(typeof(t)), TableCore.namesof(t), TableCore.columnsof(t))
function _show(io::IO, schema::String, names::Vector{String}, cols::Vector{Column})
    nr, nc = isempty(cols) ? 0 : nrows(cols[1]), length(cols)
    println(io, nr, "×", nc, " Table", schema)
    nc == 0 && return nothing
    shown = min(nr, 8)
    cells = [TableCore.celltexts(compiled_for(cols[k]), shown) for k in 1:nc]
    w = [max(length(names[k]), maximum(length, cells[k]; init = 0)) for k in 1:nc]
    print(io, join((rpad(names[k], w[k]) for k in 1:nc), "  "))
    for i in 1:shown+1
        print(io, "\n", join((rpad(cells[k][i], w[k]) for k in 1:nc), "  "))
    end
    nr > shown && print(io, "\n⋮ (", nr - shown, " more rows)")
    return nothing
end

include("schema.jl")

"One line: the cells there are, and what they are."
function Base.show(io::IO, s::ColSummary)
    print(io, s.name, ": ", s.n - s.nmissing, " of ", s.eltype)
    s.nmissing > 0 && print(io, ", ", s.nmissing, " missing")
    if s.numeric
        print(io, ", mean ", round(s.mean; sigdigits = 4), ", std ", round(s.std; sigdigits = 4), ", min ", s.min, ", max ", s.max)
    elseif s.ndistinct > 0
        print(io, ", ", s.ndistinct, " distinct")
    end
end

"""
    floats(t, name; skipmissing = false)

Column `name` as `Float64`s. A missing cell is an error, unless `skipmissing` leaves such cells out.
"""
TableCore.floats(t::Table, name::Union{Symbol,AbstractString}; skipmissing::Bool = false) =
    TableCore.floats(compiled_for(TableCore.column(t, String(name))), skipmissing)::Vector{Float64}
"The names of the columns whose cells are numbers (missing cells allowed)."
numericnames(t::Table) = String[s.name for s in TableCore.describe(t) if s.numeric]

Base.show(io::IO, t::Table) = print(io, size(t, 1), "×", size(t, 2), " Table(", join(TableCore.namesof(t), ", "), ")")

"Per column one line: for numbers mean, sample standard deviation, min, max and sum; otherwise the distinct cells; missing cells counted."
# (not `rpad`: Base's `repeat` at a `Char` or a `String` is a call a trimmed build cannot resolve, in
# plain Julia too)
function _pad(s::String, n::Int)
    io = IOBuffer()
    print(io, s)
    for _ in (length(s) + 1):n
        print(io, ' ')
    end
    return String(take!(io))
end
Base.@nospecializeinfer function summary_text(@nospecialize(t::Table))
    io = IOBuffer()
    for s in TableCore.describe(t)
        if s.numeric
            print(io, _pad(s.name, 6), " mean ", round(s.mean; digits = 4), "  std ", round(s.std; digits = 4),
                  "  min ", s.min, "  max ", s.max, "  sum ", round(s.sum; digits = 4))
        else
            print(io, _pad(s.name, 6), " ", s.eltype, ", ", s.ndistinct, " distinct of ", s.n)
        end
        println(io, s.nmissing > 0 ? string("  missing ", s.nmissing) : "")
    end
    return String(take!(io))
end

# a precompile workload, run while the package image is built: the cell types a reader produces,
# and the table's operations
if Base.generating_output(true)
    let
    t = table("x" => [0.5, 1.5, 2.5], "n" => [3, 1, 2], "s" => ["b", "a", "c"])
    summary_text(t)
    sprint(show, MIME"text/plain"(), t)
    sprint(show, MIME"text/plain"(), sortby(t, "n"))
    head(select(t, "x", "s"), 2)
    floats(t, "x"); floats(t, "n")
    floats(t, colnames(t)[1])
    m = table("a" => Option{Float64}[1.0, missing, 2.0], "b" => Option{Int}[missing, 1, 2], "c" => Option{String}["x", missing, "y"])
    summary_text(m)
    floats(m, "a"; skipmissing = true)
    numericnames(m)
    # the same through a schema: what is compiled for a column's type serves every schema
    s = TableCore.Table{@NamedTuple{a::Option{Float64}, b::Option{Int}, c::Option{String}}}(TableCore.colnames(m), TableCore.columnsof(m))
    sprint(show, MIME"text/plain"(), s)
    sprint(show, MIME"text/plain"(), schema(s))
    sprint(show, MIME"text/plain"(), _fitting(:Row, Any[t, m], Pair{Symbol,Any}[])[1])
    sprint(show, MIME"text/plain"(), describe(s))
    d = dropmissing(s, :a, :b, :c)
    d[d.c .== "x", :]
    d[[true], :]
    sortby(s, :a)[1:1, :]
    sortby(s, :b)
    end
end

end
