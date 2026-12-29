#
# Unit tests for the shared functions in functions.ps1 (Get-ImageTags is covered by tags.tests.ps1)
#

BeforeAll {
    . $PSScriptRoot/functions.ps1
}

Describe 'Select-TestDistro' {
    It 'prefers the default distro over the alphabetical order' {
        Select-TestDistro -Distros @('bookworm', 'jammy', 'noble', 'trixie') -DefaultDistro 'trixie' | Should -Be 'trixie'
    }

    It 'falls back to the first distro when the default one is not available' {
        Select-TestDistro -Distros @('jammy', 'noble') -DefaultDistro 'trixie' | Should -Be 'jammy'
    }

    It 'returns nothing when there are no distros' {
        Select-TestDistro -Distros @() -DefaultDistro 'trixie' | Should -BeNullOrEmpty
    }
}
