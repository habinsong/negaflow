<#
.SYNOPSIS
    함께 배포하는 카메라 RAW 디코더 `libraw.dll` 을 고정된 upstream 소스에서 빌드한다.

.DESCRIPTION
    Windows 는 카메라 RAW codec 을 기본 제공하지 않는다. Microsoft 공식 WIC 문서가 기본
    제공이라고 적은 codec 은 BMP·GIF·ICO·JPEG·JPEG XR·PNG·TIFF·HD Photo·DDS 아홉 개뿐이고
    RAW 은 Microsoft Store 의 별도 무료 패키지 `Raw Image Extension` 이다. macOS 는 ImageIO
    에 RAW 이 들어 있으므로, 이 DLL 이 없으면 같은 파일이 맥에서는 열리고 Windows 에서만
    안 열린다.

    저장소에 바이너리를 넣지 않는다. `negaflow-scanner-sane` 의 SANE 런타임과 같은 규율로
    **고정된 URL + SHA-256 + 빌드 레시피**만 두고 이 스크립트가 만든다.

.PARAMETER OutputDirectory
    빌드한 `libraw.dll` 을 놓을 곳. 기본값은 x64-release native 출력 폴더다.

.PARAMETER WorkRoot
    소스를 풀고 빌드할 작업 디렉터리. 기본값은 저장소의 build-libraw\ (gitignore 대상).

.EXAMPLE
    powershell -NoProfile -ExecutionPolicy Bypass -File .\scripts\build-libraw.ps1
#>
[CmdletBinding()]
param(
    [ValidateSet('x64', 'ARM64')]
    [string]$Architecture = 'x64',
    [string]$OutputDirectory,
    [string]$WorkRoot,
    [switch]$Clean
)

$ErrorActionPreference = 'Stop'
Set-StrictMode -Version Latest

# ── 고정된 upstream ──────────────────────────────────────────────────────────
# 버전을 올릴 때는 URL 과 해시를 같이 고치고, THIRD-PARTY-NOTICES.md 와
# third_party\manifest\components.json 의 같은 값도 함께 고친다.
# **릴리스가 아니라 고정된 커밋입니다.**
#
# 안정판 0.22 계열의 카메라 목록에는 ILCE-7M2/7M3/7M4 는 있고 **7M5(A7 V)가 없어**,
# 실기 파일 하나가 열리지 않았습니다(2026-08-26 실측). upstream master 에는 들어 있고
# libraw.org 은 스냅샷 tarball 을 배포하지 않으므로, GitHub 이 그 커밋으로 만들어 주는
# 아카이브를 URL 과 SHA-256 으로 고정합니다. 해시가 달라지면 이 스크립트가 그 자리에서 멈춥니다.
#
# 2026-12-22 에 202611 스냅샷 뒤의 커밋(2026-12-20)으로 올렸습니다. 손상된 CR3·X3F·DNG·CIFF 파일의
# 경계 검사와 X-Trans 타일 경계 수정이 들어 있습니다. 로컬 RAW 167 개를 앞 커밋과 비교해 150 개는
# 화소가 그대로였고, X-Trans 12 개는 타일 경계의 약 0.6 % 화소만 달라졌습니다.
#
# 올릴 때는 커밋과 해시를 같이 고치고, THIRD-PARTY-NOTICES.md 와
# third_party\manifest\components.json 의 같은 값도 함께 고친다.
$LibRawCommit = '3ad55c348d23749079256c010193b1341343cbf9'
$LibRawVersion = "0.23.0-snapshot202611+$($LibRawCommit.Substring(0, 7))"
$LibRawUrl = "https://github.com/LibRaw/LibRaw/archive/$LibRawCommit.tar.gz"
$LibRawSha256 = '5ac3144299695d4cf2ae5092e08152425ce6fa6bc195c0fa96d40a18637b046d'

$scriptDir = Split-Path -Parent $MyInvocation.MyCommand.Path
$repoRoot = Split-Path -Parent $scriptDir
if (-not $WorkRoot) { $WorkRoot = Join-Path $repoRoot 'build-libraw' }
$archLower = $Architecture.ToLowerInvariant()
if (-not $OutputDirectory) {
    $OutputDirectory = Join-Path $repoRoot "out\build\native\$archLower-release\Release"
}

if ($Clean -and (Test-Path $WorkRoot)) { Remove-Item -Recurse -Force $WorkRoot }
New-Item -ItemType Directory -Force -Path $WorkRoot | Out-Null

# ── 1. 소스를 받고 해시를 확인한다 ───────────────────────────────────────────
$archive = Join-Path $WorkRoot "LibRaw-$LibRawVersion.tar.gz"
if (-not (Test-Path $archive)) {
    Write-Host "LibRaw $LibRawVersion 소스를 받는다"
    Invoke-WebRequest -Uri $LibRawUrl -OutFile $archive -UseBasicParsing
}
$actual = (Get-FileHash -LiteralPath $archive -Algorithm SHA256).Hash.ToLowerInvariant()
if ($actual -ne $LibRawSha256) {
    throw "LibRaw 소스 해시가 다르다. 기대 $LibRawSha256, 실제 $actual"
}
Write-Host "SHA-256 확인: $actual"

# ── 2. 푼다 ──────────────────────────────────────────────────────────────────
# GitHub 아카이브는 커밋 이름으로 풀립니다.
$sourceDir = Join-Path $WorkRoot "LibRaw-$LibRawCommit"
# 패치를 얹으므로 매번 새로 푼다. 예전 빌드가 남긴 트리에는 패치가 없거나 두 번 들어간다.
if (Test-Path $sourceDir) { Remove-Item -Recurse -Force $sourceDir }
& tar.exe -xzf $archive -C $WorkRoot
if ($LASTEXITCODE -ne 0) { throw "LibRaw 소스를 풀지 못했다 (exit $LASTEXITCODE)." }

# LibRaw 패치(scripts\libraw\*.patch)를 이름 순서로 얹는다. `nikon-he-disabled` 를 뺀 나머지는 패치 없이
# 직렬로 지은 것과 비트 단위로 같은 출력을 낸다.
#   ahd-parallel-tiles: Bayer 타일을 128 화소로 줄여 하나씩 나눠 준다. upstream 은 512 화소 타일의
#     행만 나누는데 24 MP 한 장에 여덟 줄뿐이다. 타일마다 취소를 확인한다.
#   half-size-row-pairs: 반 크기에서는 센서의 두 행이 출력 한 행에 쓴다. 그 두 행을 한 스레드에 둔다.
#     upstream 은 순서 없이 돌려 X-Trans 첫 화면이 실행마다 달랐다.
#   mem-image-parallel-rows: 마지막 출력 복사(방향 적용 포함)를 행 단위로 나눈다.
#   raw-decoders-parallel: CR2 무손실 JPEG·NEF Huffman 데이터를 브리지의 병렬 해독기로 풀고(이
#     기계 실측 unpack: CR2 245~425 ms → 43~86 ms, 52 MP 1,020 → 181 ms, NEF 198~401 → 35~62 ms),
#     ARW2 는 프레임을 한 번에 읽어 행을 나눠 푼다(100 → 20 ms). 해당하지 않거나 손상 기미가
#     있으면 같은 자리로 되감아 LibRaw 의 원래 고리가 돈다.
#   nikon-he-disabled: Nikon HE/HE*(JPEG XS) 디코더를 바이너리에서 뺀다. 필수 특허를 풀이
#     로열티 조건으로 라이선스한다. 그런 NEF 는 지금까지처럼 지원하지 않는 형식이다.
#   xtrans-parallel-tiles: 스레드 하나가 타일 하나를 처음부터 끝까지 맡고, 타일 안의 단계들은 앞
#     단계를 몇 행 뒤에서 따라간다. upstream 은 타일 행만 나누는데 26 MP 한 장에 아홉 줄뿐이다.
#     타일마다 취소를 확인하고, 타일 앞의 초록 최소·최대 준비는 서로 닿지 않는 행 묶음별로
#     나눠 돈다(RAF 107 → 9 ms).
# 이 기계 실측(dcraw_process, 24 MP): RAF 970 → 680 ms, CR2 345 → 208, ARW 365 → 237, CR3 375 → 237.
$libRawPatches = @(Get-ChildItem -LiteralPath (Join-Path $scriptDir 'libraw') -Filter '*.patch' | Sort-Object Name)
if ($libRawPatches.Count -eq 0) { throw 'scripts\libraw 에 LibRaw 패치가 없다.' }
# 작업 폴더가 저장소 안에 있어도 git 이 바깥 저장소 루트 기준으로 경로를 읽지 않게 막는다.
$previousGitCeiling = $env:GIT_CEILING_DIRECTORIES
try {
    $env:GIT_CEILING_DIRECTORIES = $WorkRoot
    foreach ($libRawPatch in $libRawPatches) {
        & git.exe -C $sourceDir apply --whitespace=nowarn $libRawPatch.FullName
        if ($LASTEXITCODE -ne 0) { throw "LibRaw 패치를 적용하지 못했다: $($libRawPatch.Name) (exit $LASTEXITCODE)" }
    }
} finally {
    $env:GIT_CEILING_DIRECTORIES = $previousGitCeiling
}
$patched = Get-Content -Raw -LiteralPath (Join-Path $sourceDir 'src\demosaic\xtrans_demosaic.cpp')
if ($patched -notmatch 'The unit of work is one tile') { throw 'X-Trans 패치가 소스에 들어가지 않았다.' }
# 같은 패치가 타일 앞에 LibRaw 의 취소 확인(`checkCancel`)을 둔다. 앱이 사진을 넘기면 앞 사진의
# X-Trans 디모자이크(RAF 한 장 0.7 초)를 끝까지 기다리지 않고 끊는다.
if ($patched -notmatch 'A cancel request is honoured before every tile') { throw 'X-Trans 취소 지점이 소스에 들어가지 않았다.' }
if ($patched -notmatch 'bound groups of rows') { throw 'X-Trans 준비 단계 패치가 소스에 들어가지 않았다.' }
$patched = Get-Content -Raw -LiteralPath (Join-Path $sourceDir 'src\demosaic\ahd_demosaic.cpp')
if ($patched -notmatch 'The unit of work is one tile') { throw 'Bayer 타일 패치가 소스에 들어가지 않았다.' }
$patched = Get-Content -Raw -LiteralPath (Join-Path $sourceDir 'src\preprocessing\raw2image.cpp')
if ($patched -notmatch 'Two rows at a time') { throw '반 크기 행 묶음 패치가 소스에 들어가지 않았다.' }
$patched = Get-Content -Raw -LiteralPath (Join-Path $sourceDir 'src\decoders\decoders_dcraw.cpp')
foreach ($marker in @('negaflow_ljpeg_parallel(ifp', 'negaflow_nikon_parallel(ifp', 'decode_row(frame')) {
    if (-not $patched.Contains($marker)) { throw "RAW 해독 병렬화 패치가 소스에 들어가지 않았다: $marker" }
}
$patched = Get-Content -Raw -LiteralPath (Join-Path $sourceDir 'src\decoders\nikonhe.cpp')
if ($patched -notmatch '#ifndef NEGAFLOW_LIBRAW_NIKON_HE') { throw 'Nikon HE 디코더 제외 패치가 소스에 들어가지 않았다.' }
$patched = Get-Content -Raw -LiteralPath (Join-Path $sourceDir 'src\postprocessing\mem_image.cpp')
if ($patched -notmatch 'Rows are independent copies') { throw '출력 복사 패치가 소스에 들어가지 않았다.' }
# macOS 와 같은 프리뷰 브리지(`scripts\libraw\native-preview-bridge.cpp`)를 DLL 에 함께 넣는다.
# 반 크기 첫 화면(`negaflow_libraw_preview_mode`)이 RAF 한 장의 처리 1,207 ms 를 55 ms 로
# 줄인다(이 기계 실측). 메이크파일 규칙은 `native-preview-bridge-msvc.patch` 가 더한다.
$previewBridge = Join-Path $scriptDir 'libraw\native-preview-bridge.cpp'
if (-not (Test-Path -LiteralPath $previewBridge)) { throw "프리뷰 브리지 소스가 없다: $previewBridge" }
$bridgeDirectory = Join-Path $sourceDir 'src\negaflow'
New-Item -ItemType Directory -Force -Path $bridgeDirectory | Out-Null
Copy-Item -LiteralPath $previewBridge -Destination (Join-Path $bridgeDirectory 'native_preview_bridge.cpp') -Force
$patched = Get-Content -Raw -LiteralPath (Join-Path $sourceDir 'Makefile.msvc')
if ($patched -notmatch 'native_preview_bridge\.obj') { throw '프리뷰 브리지 메이크파일 패치가 들어가지 않았다.' }

# ── 3. MSVC 로 빌드한다 ──────────────────────────────────────────────────────
# LibRaw 의 CMake 스크립트는 upstream 이 공식 지원하지 않는다(README.cmake). 저장소가
# 함께 주는 Makefile.msvc 를 그대로 쓴다. 추가 의존성(RawSpeed·DNG SDK·LCMS·JPEG)은
# 전부 끈 기본값이다.
#
# **CRT 는 정적으로 링크한다.** Makefile.msvc 의 기본은 `/MD` 라, 만들어진 libraw.dll 이
# MSVCP140.dll·VCRUNTIME140.dll·VCRUNTIME140_1.dll 을 요구한다 - 그것들은 Windows 구성품이
# 아니라 Visual C++ 재배포 패키지다. 개발 기계에는 늘 깔려 있어 드러나지 않지만, 없는 PC 에서는
# libraw.dll 이 아예 로드되지 않아 RAW 가져오기가 통째로 죽는다. `COPT_OPT` 은 Makefile.msvc
# 자신이 열어 둔 확장 자리이고 `$(COPT)` 안에서 `/MD` 뒤에 놓이므로, 여기 `/MT` 를 주면
# cl 이 마지막 것을 쓴다(D9025). native 쪽 CMakeLists 도 같은 `MultiThreaded` 다.
$vswhere = "${env:ProgramFiles(x86)}\Microsoft Visual Studio\Installer\vswhere.exe"
if (-not (Test-Path $vswhere)) { throw "vswhere 를 찾지 못했다: $vswhere" }
$vcComponent = if ($Architecture -eq 'ARM64') { 'Microsoft.VisualStudio.Component.VC.Tools.ARM64' } else { 'Microsoft.VisualStudio.Component.VC.Tools.x86.x64' }
$vsPath = & $vswhere -latest -products * -requires $vcComponent -property installationPath
if (-not $vsPath) { throw "MSVC $Architecture 도구를 가진 Visual Studio 설치를 찾지 못했다." }
$vcvars = if ($Architecture -eq 'ARM64') {
    $arm64Native = Join-Path $vsPath 'VC\Auxiliary\Build\vcvarsarm64.bat'
    if (Test-Path $arm64Native) { $arm64Native } else { Join-Path $vsPath 'VC\Auxiliary\Build\vcvarsamd64_arm64.bat' }
} else {
    Join-Path $vsPath 'VC\Auxiliary\Build\vcvars64.bat'
}
if (-not (Test-Path $vcvars)) { throw "vcvars 스크립트를 찾지 못했다: $vcvars" }

foreach ($sub in @('bin', 'lib', 'object')) {
    New-Item -ItemType Directory -Force -Path (Join-Path $sourceDir $sub) | Out-Null
}
# nmake 는 컴파일 플래그가 바뀌어도 다시 만들지 않는다 - 남아 있는 .obj 는 예전 CRT 로
# 만들어진 것이므로 지우고 시작한다.
foreach ($sub in @('bin', 'lib', 'object')) {
    $stale = Join-Path $sourceDir $sub
    if (Test-Path $stale) { Get-ChildItem -LiteralPath $stale -File | Remove-Item -Force }
}

# **OpenMP 를 켠다.** LibRaw 에는 `#pragma omp` 가 44 곳 있고, 그 대부분이 디모자이크다.
# 끄고 빌드하면 한 장을 내보내는 데 코어 하나만 쓴다 - 실측(제조사별 RAW 8 장, TIFF16,
# 한 장씩): 50.2 초에서 30.4 초로, 가장 느린 Fujifilm X-Trans 는 14.11 초에서 4.49 초로
# 줄었다. X-Trans 는 위 패치가 있어야 직렬 빌드와 같은 출력이 나온다. 대가는 `vcomp140.dll`
# 한 개이며, 설치본에 함께 싣는다.
Write-Host "MSVC x64 로 libraw.dll 을 빌드한다 (정적 CRT · OpenMP)"
& cmd /c "`"$vcvars`" >nul 2>&1 && cd /d `"$sourceDir`" && nmake -f Makefile.msvc COPT_OPT=`"/MT /openmp`" bin\libraw.dll"
if ($LASTEXITCODE -ne 0) { throw "libraw.dll 빌드가 실패했다 (exit $LASTEXITCODE)." }

$built = Join-Path $sourceDir 'bin\libraw.dll'
if (-not (Test-Path $built)) { throw "빌드 산출물이 없다: $built" }

# 정적으로 링크됐는지 결과로 확인한다. 플래그가 먹지 않아도 빌드는 성공하고, 그 차이는
# Visual C++ 재배포 패키지가 없는 기계에서만 드러난다 - 여기서 잡지 않으면 사용자가 잡는다.
$imports = (& cmd /c "`"$vcvars`" >nul 2>&1 && dumpbin /dependents `"$built`"") -join "`n"
$dynamicCrt = @('MSVCP140', 'VCRUNTIME140', 'MSVCR') |
    Where-Object { $imports -match $_ }
if ($dynamicCrt) {
    throw ("libraw.dll 이 아직 Visual C++ 재배포 런타임을 요구한다: " +
        "$($dynamicCrt -join ', '). /MT 가 먹지 않았다.")
}
# OpenMP 런타임 하나만 예외다. 정적으로 링크할 수 없는 대신 설치본에 함께 싣는다.
if ($imports -notmatch 'VCOMP140') {
    throw 'libraw.dll 이 OpenMP 를 쓰지 않는다. /openmp 가 먹지 않았다.'
}
Write-Host "CRT 정적 링크 확인 · OpenMP 켜짐 (필요한 곁 DLL 은 vcomp140.dll 하나)"

# 그 vcomp140.dll 을 배포 자료와 같은 자리에 놓는다. 설치본을 만드는 쪽이 집어간다.
$redistRoot = Join-Path $vsPath 'VC\Redist\MSVC'
$openMpPattern = "\\$archLower\\"
$openMpRuntime = Get-ChildItem -LiteralPath $redistRoot -Recurse -Filter 'vcomp140.dll' -ErrorAction SilentlyContinue |
    Where-Object { $_.FullName -match $openMpPattern } |
    Sort-Object FullName |
    Select-Object -Last 1
if ($null -eq $openMpRuntime) {
    throw "vcomp140.dll ($Architecture) 을 못 찾았다: $redistRoot. Visual Studio 의 OpenMP 재배포 구성 요소가 필요하다."
}
# 출력 폴더가 아직 없으면 Copy-Item 이 그 경로에 파일을 만든다. 폴더부터 만든다.
New-Item -ItemType Directory -Force -Path $OutputDirectory | Out-Null
Copy-Item -LiteralPath $openMpRuntime.FullName -Destination $OutputDirectory -Force
Write-Host "OpenMP 런타임: $($openMpRuntime.FullName)"

# ── 4. C API 심볼이 전부 있는지 확인한다 ─────────────────────────────────────
# 없는 심볼이 하나라도 있으면 native 쪽 `libraw_decoder_available()` 이 통째로 거부하므로,
# 배포 전에 여기서 잡는다.
$required = @(
    'libraw_init', 'libraw_open_wfile', 'libraw_unpack', 'libraw_dcraw_process',
    'libraw_dcraw_make_mem_image', 'libraw_dcraw_clear_mem', 'libraw_close',
    'libraw_set_output_bps', 'libraw_set_output_color', 'libraw_set_gamma',
    'libraw_set_no_auto_bright', 'libraw_set_highlight', 'libraw_set_user_mul',
    'libraw_get_cam_mul', 'libraw_version', 'libraw_get_rgb_cam', 'libraw_set_adjust_maximum_thr')
# 선택 심볼. 없어도 RAW 현상은 되고 촬영 기록만 비므로 여기서 배포를 막지 않는다 —
# 다만 우리가 짓는 DLL 에서 빠졌다면 그것은 알아야 한다.
$optional = @('libraw_get_imgother')
# 우리가 함께 넣는 프리뷰 브리지와 그것이 기대는 LibRaw 함수입니다. 앱은 없으면 원본 크기 처리로
# 물러서지만, 이 스크립트가 지은 DLL 에서 빠졌다면 빌드가 틀린 것이므로 여기서 멈춘다.
$bridge = @('negaflow_libraw_preview_mode', 'negaflow_libraw_preview_size',
    'negaflow_libraw_make_preview', 'negaflow_libraw_cancel', 'libraw_free_image',
    'negaflow_libraw_linear_size', 'negaflow_libraw_make_linear_preview',
    'negaflow_libraw_first_preview_possible', 'negaflow_libraw_linear_header',
    'negaflow_libraw_init')
# dumpbin 은 여러 줄을 돌려주므로 **한 문자열로 합쳐서** 본다. 배열에 `-notmatch` 를 쓰면
# boolean 이 아니라 "안 맞는 원소들" 이 나와서 거의 항상 참이 된다 — 실제로 이 스크립트가
# 처음에 모든 심볼을 없다고 보고한 원인이 그것이었다.
$exports = (& cmd /c "`"$vcvars`" >nul 2>&1 && dumpbin /exports `"$built`"") -join "`n"
$missing = @($required | Where-Object { $exports -notmatch "\b$([regex]::Escape($_))\b" })
if ($missing) { throw "libraw.dll 에 필요한 C API 가 없다: $($missing -join ', ')" }
Write-Host "C API 심볼 $($required.Count) 개 확인"
$missingOptional = @($optional | Where-Object { $exports -notmatch "$([regex]::Escape($_))" })
if ($missingOptional) {
    Write-Warning "선택 C API 가 없다(촬영 기록만 비고 나머지는 그대로 동작한다): $($missingOptional -join ', ')"
} else {
    Write-Host "선택 C API 심볼 $($optional.Count) 개 확인"
}
$missingBridge = @($bridge | Where-Object { $exports -notmatch "\b$([regex]::Escape($_))\b" })
if ($missingBridge) { throw "libraw.dll 에 프리뷰 브리지 심볼이 없다: $($missingBridge -join ', ')" }
Write-Host "프리뷰 브리지 심볼 $($bridge.Count) 개 확인"

# ── 5. 출력 폴더와 LibRaw 고지 자료를 놓는다 ───────────────────────────────
New-Item -ItemType Directory -Force -Path $OutputDirectory | Out-Null
Copy-Item -LiteralPath $built -Destination $OutputDirectory -Force

# CDDL-1.0으로 배포하며 라이선스 사본과 대응 소스를 함께 둔다. 배포 payload 를 만드는 쪽이
# 집어갈 수 있도록 한곳에 모아 둔다.
$licenseDir = Join-Path $WorkRoot 'redistributable'
New-Item -ItemType Directory -Force -Path $licenseDir | Out-Null
foreach ($name in @('LICENSE.LGPL', 'LICENSE.CDDL', 'COPYRIGHT', 'Changelog.txt')) {
    $file = Join-Path $sourceDir $name
    if (Test-Path $file) { Copy-Item -LiteralPath $file -Destination $licenseDir -Force }
}
# LibRaw 를 올리면 앞 판의 소스가 여기 남는다. 배포본은 자기 소스 하나만 실어야 하므로
# (`build-release.ps1` 이 둘 이상이면 세운다) 새 것을 놓기 전에 지난 것을 치운다.
Get-ChildItem -LiteralPath $licenseDir -Filter 'LibRaw-*.tar.gz' -File |
    Where-Object { $_.Name -ne (Split-Path -Leaf $archive) } |
    Remove-Item -Force
Copy-Item -LiteralPath $archive -Destination $licenseDir -Force
Copy-Item -LiteralPath $MyInvocation.MyCommand.Path -Destination (Join-Path $licenseDir 'build-libraw.ps1') -Force
foreach ($libRawPatch in $libRawPatches) { Copy-Item -LiteralPath $libRawPatch.FullName -Destination $licenseDir -Force }
Copy-Item -LiteralPath $previewBridge -Destination $licenseDir -Force
@"
LibRaw upstream: https://github.com/LibRaw/LibRaw/tree/$LibRawCommit
This Windows distribution selects CDDL-1.0 from upstream dual licensing.
Source SHA-256: $LibRawSha256
Modified files (patches included, distributed under CDDL-1.0):
- src/decoders/nikonhe.cpp, src/utils/decoder_info.cpp:
  nikon-he-disabled.patch leaves the Nikon HE/HE* (JPEG XS) decoder out of the
  DLL; those files report an unsupported format.
- src/demosaic/xtrans_demosaic.cpp: xtrans-parallel-tiles.patch gives each
  thread one tile from start to end, and every stage of a tile follows the
  previous one a few rows behind. Before each tile it calls LibRaw's own
  checkCancel() so a cancelled preview stops early. The green bounds pass
  before the tiles runs groups of rows that do not touch each other in
  parallel.
- libraw/libraw_const.h, src/demosaic/ahd_demosaic.cpp:
  ahd-parallel-tiles.patch makes Bayer tiles 128 pixels wide instead of 512 and
  hands them out one by one, with the same cancel check before each.
- src/preprocessing/raw2image.cpp: half-size-row-pairs.patch keeps the two
  sensor rows of a half-size output row on one thread, in order. Upstream lets
  them race, and an X-Trans preview then differs from run to run.
- src/decoders/decoders_dcraw.cpp: raw-decoders-parallel.patch hands plain
  lossless JPEG (CR2) and Nikon NEF scans to the bridge's parallel Huffman
  decoders and decodes Sony ARW2 rows in parallel after reading the frame at
  once. Files outside those cases, or showing any sign of damage, rewind and
  run LibRaw's own loop.
- src/postprocessing/mem_image.cpp: mem-image-parallel-rows.patch copies
  output bitmap rows in parallel.
- Makefile.msvc: native-preview-bridge-msvc.patch links
  native-preview-bridge.cpp (Negaflow contributors, CDDL-1.0) into the DLL. It
  selects a half-size provisional preview, as on macOS, reduces
  identity-scaled linear DNGs straight from the unpacked samples, and runs
  LibRaw's three virtual per-pixel loops (scale_colors_loop,
  convert_to_rgb_loop, lin_interpolate_loop) on every core in a LibRaw
  subclass; processed images match stock LibRaw byte for byte. It also holds
  the parallel Huffman decoders the decoders_dcraw.cpp patch calls.
Apart from the Nikon HE change, the patched DLL matches an unpatched serial
build on the tested RAW files.
To rebuild, use a Negaflow source checkout with the included build-libraw.ps1
and the patches in scripts/libraw/. The exact upstream archive is included.
"@ | Set-Content -LiteralPath (Join-Path $licenseDir 'README.txt') -Encoding UTF8

$additionalNotice = Join-Path $repoRoot '..\negaflow-mac\Config\LibRaw-Third-Party-Notices.txt'
if (Test-Path -LiteralPath $additionalNotice -PathType Leaf) {
    Copy-Item -LiteralPath $additionalNotice -Destination $licenseDir -Force
} else {
    Write-Warning 'Supplemental LibRaw notice is missing; upstream source and licence files are retained.'
}

$hash = (Get-FileHash -LiteralPath (Join-Path $OutputDirectory 'libraw.dll') -Algorithm SHA256).Hash.ToLowerInvariant()
Write-Host "libraw.dll → $OutputDirectory"
Write-Host "SHA-256: $hash"
Write-Host "CDDL 배포 자료(라이선스 + 대응 소스): $licenseDir"
