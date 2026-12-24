# Schemas: the rules on a schema, what a selection and a filter say about it. Each takes a schema and names and
# gives the schema of the result: a `NamedTuple` type, or `S` itself where nothing changes.
#
# They are functions of types and names alone, so the compiler runs them (`:foldable`): where the names are written
# in the code, the result's type is known in a session and in a build. A plain module: no trait occurs here, and
# they compute with types whose own types are not known, which code of a trait module leaves to run time.
module Schemas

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

end
