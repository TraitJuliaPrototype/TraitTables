# Schemas: the rules on a schema, what a selection and a filter say about it. Each takes a schema and names and
# gives the schema of the result: a `NamedTuple` type, or `S` itself where nothing changes.
#
# They are functions of types and names alone, so the compiler runs them (`:foldable`): where the names are written
# in the code, the result's type is known in a session and in a build. A plain module: no trait occurs here, and
# they compute with types whose own types are not known, which code of a trait module leaves to run time.
module Schemas
using TraitWorld: Option

"The type of a value that is there, in a column whose cells are of type `T`."
Base.@assume_effects :foldable valuetype(@nospecialize(T::Type)) = T isa DataType && T <: Option ? T.parameters[1]::Type : T

"""
The error of a name that is no column of the schema `S`. Its text is known where the name is, so what checks a program says it
before the program runs. (Strings are put together one by one: a build has a `join` of its own, and runs no code with it when
it compiles.)
"""
Base.@assume_effects :foldable function nocolumn(::Type{S}, name::Symbol) where {S}
    text = string("no column \"", String(name), "\"; the columns are")
    for n in fieldnames(S)
        text = string(text, n === fieldname(S, 1) ? " " : ", ", String(n))
    end
    throw(ArgumentError(text))
end

"`name`, a column of the schema `S`: an error where it is none. A table without a schema is asked when the program runs."
Base.@assume_effects :foldable named(::Type{S}, name::Symbol) where {S} = S === Any || hasfield(S, name) ? name : nocolumn(S, name)

"The schema `S` with the fields `names`, in that order."
Base.@assume_effects :foldable function selected(::Type{S}, names::Tuple{Vararg{Symbol}}) where {S}
    S === Any && return Any
    names === fieldnames(S) && return S
    Ts = Any[]
    for n in names
        push!(Ts, fieldtype(S, named(S, n)))
    end
    return NamedTuple{names, Tuple{Ts...}}
end

"The schema `S` where the fields `names` hold no missing cell; without names, no field does."
Base.@assume_effects :foldable function present(::Type{S}, names::Tuple{Vararg{Symbol}}) where {S}
    S === Any && return Any
    foreach(n -> named(S, n), names)
    Ts = Any[]
    changed = false
    for n in fieldnames(S)
        T = fieldtype(S, n)
        P = isempty(names) || n in names ? valuetype(T) : T
        changed |= P !== T
        push!(Ts, P)
    end
    return changed ? NamedTuple{fieldnames(S), Tuple{Ts...}} : S
end

end
