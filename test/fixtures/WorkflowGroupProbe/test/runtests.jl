using Test

@testset "Workflow test group" begin
    group = get(ENV, "GROUP", nothing)
    custom_group = get(ENV, "SCIML_WORKFLOW_TEST_GROUP", nothing)
    @test (group, custom_group) in (("ProbeDefault", nothing), (nothing, "ProbeCustom"))
end
