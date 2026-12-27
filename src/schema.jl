# The schema of a table read to look at it: printed (`schema(t)`), or defined in the session (`@schema Visit t`).

"The schema that tables' columns ask for, a struct: what `schema(t)` and `@schema Visit t` give, and print."
struct Schema
    name::String
    names::Vector{String}
    types::Vector{String}
    valueless::Vector{Bool}            # the columns with no cell that is a value: their types are no more than a guess
    left::Vector{String}               # the columns that only some of the tables have
end
"""
    schema(t, name = :Row)

The struct a table's columns ask for, to paste into the program:

    julia> schema(TraitCSV.read("visit1.csv"), :Visit)
    struct Visit
        group::String
        hour::Int
        conc::Option{Float64}
    end

The types are those of the cells there are. Before the program reads other files, check each: where a cell may be
missing in another file, write `Option{T}`. At the prompt, [`@schema`](@ref) defines the struct.
"""
schema(t::Table, name::Union{Symbol,AbstractString} = :Row) =
    Schema(String(name), TableCore.colnames(t), String[TableCore.celltypetext(c)::String for c in TableCore.columnsof(t)],
           Bool[_valueless(typeof(t), c) for c in TableCore.columnsof(t)], String[])
const RESERVED = ("baremodule", "begin", "break", "catch", "const", "continue", "do", "else", "elseif", "end", "export", "finally",
                  "for", "function", "global", "if", "import", "let", "local", "macro", "module", "quote", "return", "struct",
                  "try", "using", "while")
_fieldname(n::String) = Base.isidentifier(n) && !(n in RESERVED) ? n : string("var", repr(n))
function Base.show(io::IO, ::MIME"text/plain", s::Schema)
    println(io, "struct ", s.name)
    for k in eachindex(s.names)
        println(io, "    ", _fieldname(s.names[k]), "::", s.types[k], s.valueless[k] ? "    # no value in this table: a guess" : "")
    end
    print(io, "end")
    isempty(s.left) || print(io, "\n# not in every table, left out: ", join(s.left, ", "))
end
Base.print(io::IO, s::Schema) = show(io, MIME"text/plain"(), s)

# whether the cells of a column say nothing of its type: there are none, or all are missing
_valueless(::Type{Table{S}}, c::Column) where {S} = S === Any && all(i -> ismissing(cell(c, i)), 1:nrows(c))

"""
    @schema Visit t
    @schema Visit t hour::Option{Int}
    @schema Visit t1 t2 t3

At the prompt: defines the struct `Visit` from the table `t`, read to look at it, and shows it. Then
`TraitCSV.read(path, Visit)` reads any file that fits it.

    julia> t = TraitCSV.read("visit1.csv");

    julia> @schema Visit t
    struct Visit
        group::String
        hour::Int
        conc::Option{Float64}
    end

- **A field stated beside the tables is as stated.** One table shows no more than its own cells: where a cell may be missing
  in another file, state `Option{T}`.
- **Several tables give the schema that fits all:** the columns all have, `Option{T}` where one has a missing cell,
  `Float64` where one has it and another `Int`, `String` where one has text and another numbers.
- **A column without any value** says nothing of its type: it is to be stated.
- **Used again,** it defines the struct again, as at the prompt a struct typed again is; read the file again with it.
- **A program built from the session** holds the struct as the session does: it does not read the files `t` came from.
- **Only at the prompt.** In a file or a package, the program would have another schema with each file it is loaded beside.
  There the macro raises an error that shows the struct to write in its place.
"""
macro schema(name, args...)
    name isa Symbol || throw(ArgumentError("`@schema Visit t`: the first is the schema's name, not `$name`"))
    tables, stated = Any[], Any[]
    for a in args
        if Meta.isexpr(a, :(::), 2) && a.args[1] isa Symbol
            push!(stated, :($(QuoteNode(a.args[1])) => $(esc(a.args[2]))))
        else
            push!(tables, esc(a))
        end
    end
    isempty(tables) && throw(ArgumentError("`@schema $name t`: the schema is made from a table, and none is given"))
    # (`latestworld`: a definition of the prompt, no part of a function)
    return Expr(:block, :(s = _define_schema($__module__, $(QuoteNode(name)), $(QuoteNode(__source__)), Any[$(tables...)], Pair{Symbol,Any}[$(stated...)])),
                Expr(:latestworld), :s)
end

function _define_schema(mod::Module, name::Symbol, source::LineNumberNode, tables::Vector{Any}, stated::Vector{Pair{Symbol,Any}})
    for t in tables
        t isa Table || throw(ArgumentError("`@schema $name`: $(_said(t)) is no table"))
    end
    for (n, T) in stated
        T isa Type || throw(ArgumentError("`@schema $name`: `$n::$(_said(T))` states no type"))
    end
    s, types = _fitting(name, tables, stated)
    names, valueless = s.names, s.valueless
    _check_names(name, names)
    if any(valueless)
        n = names[valueless]
        throw(ArgumentError(string("`@schema $name`: no table here has a value in column ", join(n, ", "), ", so the file does not say its type. State it: `@schema $name … ",
            join((string(_fieldname(x), "::T") for x in n), " "), "`")))
    end
    if Base.generating_output() || isfile(String(something(source.file, "")))
        throw(ArgumentError("`@schema` is for the prompt: in a file, the program's schema would follow from what file it finds when it is loaded. Write the struct in its place:\n$s"))
    end
    _check_free(mod, name)
    fields = Any[Expr(:(::), Symbol(n), T) for (n, T) in zip(names, types)]
    Core.eval(mod, Expr(:toplevel, source, Expr(:struct, false, name, Expr(:block, source, fields...))))
    return s
end
_said(@nospecialize(x)) = (s = repr(x; context = :limit => true); length(s) > 40 ? string("a value of type ", typeof(x)) : string("`", s, "`"))

function _check_names(name::Symbol, names::Vector{String})
    isempty(names) && throw(ArgumentError("`@schema $name`: no column to make a field of"))
    any(isempty, names) && throw(ArgumentError("`@schema $name`: column $(findfirst(isempty, names)) has no name, and a field needs one: name it in the file"))
    for (k, n) in enumerate(names)
        n in view(names, 1:k-1) && throw(ArgumentError("`@schema $name`: two columns are named \"$n\", and a struct has one field of a name: rename one in the file"))
    end
end
# a struct of this module is defined again; any other thing of that name stays what it is
function _check_free(mod::Module, name::Symbol)
    isdefinedglobal(mod, name) || return nothing
    v = getglobal(mod, name)
    v isa DataType && isstructtype(v) && parentmodule(v) === mod && nameof(v) === name && isconst(mod, name) && return nothing
    throw(ArgumentError(string("`", name, "` is taken: it is ", v isa Module ? "a module" : v isa Type ? string("a type of ", parentmodule(v)) :
        v isa Function ? string("a function of ", parentmodule(v)) : "a variable", ". Give the schema another name")))
end

# the schema that fits every table, and its fields' types: names as a program writes them, types, which columns have no value, and the columns left out
function _fitting(name::Symbol, tables::Vector{Any}, stated::Vector{Pair{Symbol,Any}})
    names, types, valueless, left = String[], Any[], Bool[], String[]
    for (i, t) in enumerate(tables), (n, c) in zip(TableCore.namesof(t), TableCore.columnsof(t))
        n = TableCore.asparsed(n)
        if i == 1
            push!(names, n); push!(types, eltype(c)); push!(valueless, _valueless(typeof(t), c))
        elseif !(n in names)
            n in left || push!(left, n)
        end
    end
    for t in tables[2:end]
        have = String[TableCore.asparsed(n) for n in TableCore.namesof(t)]
        gone = Bool[!(n in have) for n in names]
        append!(left, names[gone])
        foreach(v -> deleteat!(v, gone), (names, types, valueless))
        for (k, n) in enumerate(names)
            c = TableCore.columnsof(t)[findfirst(==(n), have)::Int]
            none = _valueless(typeof(t), c)
            types[k] = _fits(n, types[k], valueless[k], eltype(c), none, stated)
            valueless[k] &= none
        end
    end
    for (n, T) in stated
        k = findfirst(==(TableCore.asparsed(String(n))), names)
        k === nothing && throw(ArgumentError(string("no column \"", n, "\"", length(tables) > 1 ? " in every table" : "", "; the columns are ", join(names, ", "))))
        types[k] = T; valueless[k] = false
    end
    return Schema(String(name), names, String[TableCore.typetext(T)::String for T in types], valueless, left), types
end
# the type that holds the cells of two columns of one name; of a column without a value only whether a cell is missing counts
function _fits(name::String, @nospecialize(A), anone::Bool, @nospecialize(B), bnone::Bool, stated::Vector{Pair{Symbol,Any}})
    a, b = Schemas.valuetype(A), Schemas.valuetype(B)
    T = a === b || bnone ? a : anone ? b :
        a in (Int, Float64) && b in (Int, Float64) ? Float64 :
        (a === String && b <: Number) || (b === String && a <: Number) ? String :
        any(p -> TableCore.asparsed(String(p.first)) == name, stated) ? a :
        throw(ArgumentError("column $name is $(TableCore.typetext(a)) in one table and $(TableCore.typetext(b)) in another: state the field's type, `$(_fieldname(name))::T`"))
    # (`Missing`: a column of nothing else, from a table made by hand)
    return T !== Missing && any(C -> C <: Union{Option,Missing}, (A, B)) ? Option{T} : T
end
