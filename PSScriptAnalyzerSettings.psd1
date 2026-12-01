@{
    Severity     = @('Error', 'Warning')
    ExcludeRules = @(
        # setup.ps1 is an interactive installer: coloured console output is the point,
        # and nothing it prints is meant for the pipeline.
        'PSAvoidUsingWriteHost'
    )
}
