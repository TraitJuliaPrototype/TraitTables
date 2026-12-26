using Test, TraitTables, TraitWorld
using TraitTables.TableCore: columnsof

# a column type of the user's own: a constant column, conforming by its own methods
struct Fill; x::Float64; n::Int; end
Base.eltype(::Type{Fill}) = Float64                # the trait's equation T = eltype(Self)
TraitTables.nrows(f::Fill) = f.n
TraitTables.cell(f::Fill, i::Int) = f.x
@implement Column Fill

@testset "TraitTables" begin
    t = TraitTables.table("x" => [0.5, 1.5, 2.5], "n" => [3, 1, 2], "s" => ["b", "a", "c"])
    @test size(t) == (3, 3) && colnames(t) == ["x", "n", "s"]
    @test columnsof(t) isa Vector{Column} && all(c -> c isa Column, columnsof(t))   # each column kept as it was added
    d = describe(t)
    @test d[1].numeric && d[1].mean == 1.5 && d[1].sum == 4.5 && d[1].eltype == "Float64"
    @test d[2].numeric && d[2].min == 1.0 && d[2].eltype == "Int64"
    @test !d[3].numeric && d[3].ndistinct == 3
    s = sortby(t, "n")
    @test floats(s, "x") == [1.5, 2.5, 0.5] && floats(s, "n") == [1.0, 2.0, 3.0]
    @test colnames(select(t, "s", "x")) == ["s", "x"]
    @test size(head(t, 2)) == (2, 3)
    @test occursin("3×3 Table", sprint(show, MIME"text/plain"(), t))
    # the user's column type joins a table and runs the table's code
    addcolumn!(t, "f", Fill(2.0, 3))
    @test describe(t)[4].mean == 2.0
    @test floats(sortby(t, "s"), "f") == [2.0, 2.0, 2.0]
    @test_throws DimensionMismatch addcolumn!(t, "g", [1.0])
    @test_throws ArgumentError column(t, "nope")
    @test occursin("mean 1.5", summary_text(t))
end

@testset "TraitTables: missing cells" begin
    m = TraitTables.table("a" => Option{Float64}[1.0, missing, 3.0], "b" => Option{Int}[missing, missing, 2],
                          "c" => Option{String}["x", missing, "x"], "d" => [missing, missing, missing])
    d = describe(m)
    @test d[1].numeric && d[1].mean == 2.0 && d[1].nmissing == 1 && d[1].eltype == "Option{Float64}"
    @test d[1].std ≈ sqrt(2.0) && d[1].sum == 4.0
    @test d[2].numeric && d[2].min == 2.0 && d[2].nmissing == 2 && isnan(d[2].std)
    @test !d[3].numeric && d[3].ndistinct == 1 && d[3].nmissing == 1
    @test !d[4].numeric && d[4].eltype == "Missing" && d[4].nmissing == 3
    # a column of cells of several kinds is no column of numbers, whatever its first cell is
    d = describe(TraitTables.table("x" => Any[1.0, "two", 3.0], "y" => Any[1, 2.5, missing]))
    @test !d[1].numeric && d[1].ndistinct == 3 && isnan(d[1].mean)
    @test d[2].numeric && d[2].mean == 1.75 && d[2].nmissing == 1
    @test floats(m, "a"; skipmissing = true) == [1.0, 3.0]
    e = try; floats(m, "a"); nothing; catch e; e; end
    @test e isa ArgumentError && occursin("skipmissing", e.msg)          # the message names the fix
    @test numericnames(m) == ["a", "b"]
    @test occursin("missing 1", summary_text(m))
    @test floats(sortby(m, "a"), "a"; skipmissing = true) == [1.0, 3.0]
    # plain code's vector becomes the column of one type of cell, and is given back as it was
    p = TraitTables.table("a" => Union{Missing,Float64}[1.0, missing, 3.0], "x" => [1, 2, 3])
    @test p.a isa Vector{Option{Float64}} && isequal(p.a, m.a) && p.a[1] == 1.0
    addcolumn!(p, "b", Union{Missing,Int}[1, missing, 2])
    @test p.b isa Vector{Option{Int}}
    addcolumn!(p, "f", Fill(2.0, 3))
    q = TraitTables.plaincolumns(p)
    @test keys(q) == (:a, :x, :b, :f) && q.a isa Vector{Union{Missing,Float64}} && isequal(q.a, [1.0, missing, 3.0]) && q.x === p.x && q.f == [2.0, 2.0, 2.0]
end

# a column's code is compiled for the column's type: the table's loops hand each column over as the wrapper
# `compiled_for(c)`, whose code is compiled for the object's type (traits §7.4, §7.6); the user's own column type
# gets its own instances, at `Compiled{Fill}`
"Whether `f` holds code compiled for an argument of type `T` first."
compiled_at(f, T) = any(mi -> mi !== nothing && isdefined(mi, :cache) && mi.specTypes <: Tuple{typeof(f), T, Vararg},
                        [mi for m in methods(f) for mi in Base.specializations(m)])
@testset "TraitTables: a column's code per column type" begin
    t = TraitTables.table("x" => [1.0, 2.0, 3.0])
    addcolumn!(t, "f", Fill(2.0, 3))
    @test describe(t)[2].mean == 2.0 && floats(t, "f") == [2.0, 2.0, 2.0] && size(sortby(t, "f")) == (3, 2)
    TC = TraitTables.TableCore
    W = Compiled{Fill}
    @test compiled_at(TC.summarize, W) && compiled_at(TC.floats, W) && compiled_at(TC.take, W) &&
          compiled_at(TC.sortperm_col, W)
    # the results are the plain call's: a `Vector{Float64}` column stays one
    @test sortby(t, "f")["x"] isa Vector{Float64} && TC.take(compiled_for([1.5, 2.5]), [2]) isa Vector{Float64}
end

# a table that states its schema: a struct of one row's fields
struct Visit
    group::String
    hour::Int
    conc::Option{Float64}
end
visits() = Table{Visit}(["group", "hour", "conc"],
                        Column[["low", "high", "low", "mid"], [2, 1, 0, 3], Option{Float64}[0.5, missing, 1.5, 2.5]])

@testset "TraitTables: a schema types the columns and the rows" begin
    t = visits()
    @test (@inferred (t -> t.conc)(t)) isa Vector{Option{Float64}}
    @test (@inferred (t -> t[:hour])(t)) === t.hour && t["hour"] === t.hour
    @test (@inferred t[1]) === Visit("low", 2, 0.5) && t[end].group == "mid"
    @test eltype(t) === Visit && length(t) == 4 && [v.hour for v in t] == [2, 1, 0, 3] && first(t) === t[1]
    @test (@inferred (t -> sum(v.hour for v in t))(t)) == 6
    @test_throws "no column" t.dose
    @test sprint(print, schema(t, :Visit)) == "struct Visit\n    group::String\n    hour::Int\n    conc::Option{Float64}\nend"
    @test startswith(sprint(show, MIME"text/plain"(), t), "4×3 Table{Visit}\n")
    @test describe(t)[3].nmissing == 1 && sprint(show, describe(t)[2]) == "hour: 4 of Int64, mean 1.5, std 1.291, min 0.0, max 3.0"
end

@testset "TraitTables: a name that is no column is refused before the program runs" begin
    says = "no column \"dose\"; the columns are group, hour, conc"
    for f in (t -> length(t.dose), t -> length(t[:dose]), t -> length(select(t, :group, :dose)), t -> length(dropmissing(t, :dose)), t -> length(sortby(t, :dose)))
        @test_throws says f(visits())
        r = fully_typed(f, (Table{Visit},))
        @test !isfullytyped(r) && occursin(says, sprint(show, MIME"text/plain"(), r))
    end
    @test isfullytyped(fully_typed(t -> sum(select(t, :group, :hour).hour) + length(sortby(t, :hour)) + length(dropmissing(t, :conc).conc), (Table{Visit},)))
end

@testset "TraitTables: the rules on a schema" begin
    t = visits()
    d = @inferred (t -> dropmissing(t, :conc))(t)
    @test (@inferred (d -> d.conc)(d)) == [0.5, 1.5, 2.5] && d.conc isa Vector{Float64} && d.group == ["low", "low", "mid"]
    @test eltype(d) === @NamedTuple{group::String, hour::Int, conc::Float64}
    @test length(t) == 4 && ismissing(t.conc[2])                    # `t` is as it was
    @test dropmissing(t).conc isa Vector{Float64} && dropmissing(t, :hour).conc isa Vector{Option{Float64}}
    @test_throws "no column" dropmissing(t, :dose)
    s = @inferred (t -> select(t, :conc, :hour))(t)
    @test colnames(s) == ["conc", "hour"] && s.hour === t.hour
    # rows: a mask, row numbers, sorted; the schema stays
    low = @inferred (t -> t[t.group .== "low", :])(t)
    @test low isa Table{Visit} && low.hour == [2, 0] && t[t.hour .> 0].hour == [2, 1, 3] && t[[4, 1], :].hour == [3, 2]
    @test t[2:3, :].hour == [1, 0] && sortby(t, :hour) isa Table{Visit} && sortby(t, :hour).hour == [0, 1, 2, 3]
    @test_throws DimensionMismatch t[[true, false], :]
    @test_throws "missing" t[t.conc .> 1, :]
    @test t[coalesce.(t.conc .> 1, false), :].hour == [0, 3]
    # a table without a schema has the same operations; its types are found when it runs
    u = TraitTables.table("a" => Option{Int}[1, missing, 3], "b" => ["x", "y", "z"])
    @test dropmissing(u, :a).a == [1, 3] && u[u.b .== "y", :].b == ["y"] && u[1] == (a = 1, b = "x") && length(collect(u)) == 3
end

# The macro is the prompt's: what is written here is evaluated as an input there is
prompt(m, code) = include_string(m, code, "REPL[1]")
macro refusal(ex)
    esc(:(try $ex; "nothing refused" catch e; e isa LoadError && (e = e.error); sprint(showerror, e) end))
end
@testset "TraitTables: a schema defined at the prompt" begin
    m = Module(:Session)
    Core.eval(m, :(using TraitTables))
    set(n, t) = Core.eval(m, :($n = $t))
    names = ["group", "hour", "conc"]
    one = Table(names, Column[["low", "high"], [2, 1], Option{Float64}[0.5, missing]])
    set(:t, one)
    s = prompt(m, "@schema Visit t")
    # the struct is the one `schema(t, :Visit)` prints
    @test sprint(print, s) == sprint(print, schema(one, :Visit))
    prompt(m, replace(sprint(print, s), "Visit" => "Pasted"))
    @test fieldnames(m.Visit) == fieldnames(m.Pasted) == (:group, :hour, :conc) && fieldtypes(m.Visit) == fieldtypes(m.Pasted)
    @test String(first(methods(m.Visit)).file) == "REPL[1]"
    # stated, and defined again; the same once more is the same struct
    prompt(m, "@schema Visit t hour::Option{Int}")
    V = m.Visit
    @test fieldtype(V, :hour) == Option{Int} && fieldtype(V, :group) == String
    @test prompt(m, "@schema Visit t hour::Option{Int}; Visit") === V

    # several tables: missing in one, a number of both kinds, text in one, a column of its own, no value
    set(:u, Table(["hour", "conc", "group", "dose"], Column[[0.5], Option{Int}[missing], [3], [1.0]]))
    set(:none, Table(names, Column[Int[], Int[], Int[]]))
    s = prompt(m, "@schema Both t u none")
    @test fieldnames(m.Both) == (:group, :hour, :conc) && fieldtypes(m.Both) == (String, Float64, Option{Float64})
    @test endswith(sprint(print, s), "end\n# not in every table, left out: dose")

    # a name that is no identifier, and one the parser writes in another way
    set(:odd, Table(["conc (\u00b5g/L)", "end"], Column[[1.5], [1]]))
    prompt(m, "@schema Odd odd")
    @test fieldnames(m.Odd) == (Symbol("conc (\u03bcg/L)"), :end)
    prompt(m, "@schema Odd odd var\"conc (\u00b5g/L)\"::Option{Float64}")
    @test fieldtype(m.Odd, 1) == Option{Float64}

    # each refusal names its case, and defines nothing
    set(:gap, Table(["a", "b"], Column[[1], Option{Int}[missing]]))
    @test contains(@refusal(prompt(m, "@schema S gap")), "no table here has a value in column b, so the file does not say its type. State it: `@schema S \u2026 b::T`")
    @test contains(@refusal(prompt(m, "@schema S none")), "column group, hour, conc")
    @test fieldtypes(prompt(m, "@schema G gap b::Option{Float64}; G")) == (Int, Option{Float64})
    @test contains(@refusal(prompt(m, "@schema S t dose::Int")), "no column \"dose\"; the columns are group, hour, conc")
    set(:twice, Table(["a", "a"], Column[[1], [2]])); set(:unnamed, Table(["a", ""], Column[[1], [2]]))
    @test contains(@refusal(prompt(m, "@schema S twice")), "two columns are named \"a\"")
    @test contains(@refusal(prompt(m, "@schema S unnamed")), "column 2 has no name")
    @test contains(@refusal(prompt(m, "@schema S")), "none is given")
    @test contains(@refusal(prompt(m, "@schema S 3")), "`3` is no table")
    @test contains(@refusal(prompt(m, "@schema S t hour::3")), "states no type")
    set(:dates, Table(["hour"], Column[[true]])); set(:hours, Table(["hour"], Column[['a']]))
    @test contains(@refusal(prompt(m, "@schema S dates hours")), "column hour is Bool in one table and Char in another: state the field's type, `hour::T`")
    @test !isdefined(m, :S)
    @test contains(@refusal(prompt(m, "@schema t t")), "`t` is taken: it is a variable")
    @test contains(@refusal(prompt(m, "@schema Table t")), "`Table` is taken: it is a type of TraitTables")
    @test contains(@refusal(prompt(m, "@schema describe t")), "`describe` is taken: it is a function of TraitTables")
    # in a file, and in a function
    file = tempname(); write(file, "@schema InFile t")
    @test contains(@refusal(Base.include(m, file)), "Write the struct in its place:\nstruct InFile\n    group::String") && !isdefined(m, :InFile)
    @test_throws Exception prompt(m, "f(t) = @schema InFunction t")
    # `schema(t)` says where a type is a guess
    @test contains(sprint(print, schema(m.gap)), "b::Option{Int}    # no value in this table: a guess\n")
end
