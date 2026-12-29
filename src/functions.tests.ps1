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

Describe 'Get-MissingArchs' {
    It 'returns nothing when every expected architecture has a digest' {
        Get-MissingArchs -ExpectedArchs @('amd64', 'arm64') -Digests @{ amd64 = 'sha256:a'; arm64 = 'sha256:b' } | Should -BeNullOrEmpty
    }

    It 'returns the architecture without a digest' {
        Get-MissingArchs -ExpectedArchs @('amd64', 'arm64') -Digests @{ amd64 = 'sha256:a'; arm64 = $null } | Should -Be 'arm64'
        Get-MissingArchs -ExpectedArchs @('amd64', 'arm64') -Digests @{ amd64 = $null; arm64 = 'sha256:b' } | Should -Be 'amd64'
    }

    It 'does not require arm64 for amd64-only versions' {
        Get-MissingArchs -ExpectedArchs @('amd64') -Digests @{ amd64 = 'sha256:a'; arm64 = $null } | Should -BeNullOrEmpty
    }
}

Describe 'Image results' {
    It 'returns an empty table when the file does not exist' {
        (Read-ImageResults (Join-Path $TestDrive 'none.json')).Count | Should -Be 0
    }

    It 'reads what was saved' {
        $path = Join-Path $TestDrive 'folder/results.json'
        Save-ImageResults -Path $path -Results ([ordered]@{ '5.0.5/trixie' = 'built'; '3.0.15/noble' = 'build-failed' })
        $results = Read-ImageResults $path
        $results['5.0.5/trixie'] | Should -Be 'built'
        $results['3.0.15/noble'] | Should -Be 'build-failed'
        $results['4.0.8/trixie'] | Should -BeNullOrEmpty
    }

    It 'supports an empty table' {
        $path = Join-Path $TestDrive 'empty.json'
        Save-ImageResults -Path $path -Results @{}
        (Read-ImageResults $path).Count | Should -Be 0
    }
}
