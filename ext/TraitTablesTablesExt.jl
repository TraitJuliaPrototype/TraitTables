# A table as Tables.jl's readers take one (`DataFrame(t)`, `CSV.write`): its columns by name, a column with gaps as a
# `Vector{Union{Missing, T}}`, which is what plain code tests for a missing cell.
module TraitTablesTablesExt
using TraitTables, Tables
Tables.istable(::Type{<:Table}) = true
Tables.columnaccess(::Type{<:Table}) = true
Tables.columns(t::Table) = TraitTables.plaincolumns(t)
end
