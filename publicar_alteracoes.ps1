#requires -Version 5.1
<#
  Publica as alterações preparadas pelo Claude nos sites fabiole e movequi.

  1. Pede os dados legais do prestador (nome legal, NIF, morada...).
     Se carregares Enter no nome, só é publicada a correção das avaliações.
  2. fabiole: aplica os commits de _claude_patches (git am), preenche
     src/lib/legal/config.ts com os dados, faz commit e push -> Vercel faz deploy.
  3. movequi: preenche os dados nas páginas, faz commit e push -> Vercel faz deploy.
#>
$ErrorActionPreference = 'Stop'
# O git escreve em UTF-8; sem isto o PowerShell 5.1 estraga os acentos na saída
[Console]::OutputEncoding = [System.Text.Encoding]::UTF8
$fab = $PSScriptRoot
$mq = Join-Path (Split-Path $fab -Parent) 'movequi'
$patchDir = Join-Path $fab '_claude_patches'
$utf8 = New-Object System.Text.UTF8Encoding($false)

# No PowerShell 5.1, o stderr do git (que o push/fetch usam mesmo quando correm bem) seria
# tratado como erro com ErrorActionPreference=Stop. Estas funções correm o git com 'Continue'
# e decidem apenas pelo código de saída. Os argumentos do git são sempre passados como array.
function Invoke-Git([string]$Dir, [string[]]$GitArgs) {
    $prev = $ErrorActionPreference
    $ErrorActionPreference = 'Continue'
    try {
        $out = & git -C $Dir @GitArgs 2>&1 | ForEach-Object { "$_" }
        $code = $LASTEXITCODE
    } finally { $ErrorActionPreference = $prev }
    return [pscustomobject]@{ Code = $code; Out = @($out) }
}
function Run-Git([string]$Dir, [string[]]$GitArgs) {
    $r = Invoke-Git $Dir $GitArgs
    if ($r.Code -ne 0) { throw "git $($GitArgs -join ' ') falhou em ${Dir}:`n$($r.Out -join "`n")" }
    return (($r.Out | Out-String).Trim())
}
function Git-Ok([string]$Dir, [string[]]$GitArgs) {
    return ((Invoke-Git $Dir $GitArgs).Code -eq 0)
}
function Show-Git([string]$Dir, [string[]]$GitArgs) {
    $r = Invoke-Git $Dir $GitArgs
    $r.Out | Out-Host
    return $r.Code
}
function Commit-File {
    param([string]$Dir, [string]$Message)
    $tmp = [IO.Path]::GetTempFileName()
    [IO.File]::WriteAllText($tmp, $Message, $utf8)
    try { Run-Git $Dir @('commit', '-q', '-F', $tmp) | Out-Null } finally { Remove-Item $tmp -Force }
}
function Test-Nif([string]$n) {
    if ($n -notmatch '^\d{9}$') { return $false }
    $sum = 0
    for ($i = 0; $i -lt 8; $i++) { $sum += [int]::Parse($n[$i]) * (9 - $i) }
    $r = $sum % 11
    $check = if ($r -lt 2) { 0 } else { 11 - $r }
    return ($check -eq [int]::Parse($n[8]))
}
function Ask-Nif([string]$label) {
    while ($true) {
        $v = (Read-Host $label).Trim() -replace '\s', ''
        if (Test-Nif $v) { return $v }
        Write-Host '  NIF inválido (9 algarismos com dígito de controlo correto). Tenta outra vez.' -ForegroundColor Yellow
    }
}
function Ask-Required([string]$label) {
    while ($true) {
        $v = (Read-Host $label).Trim()
        if ($v) { return $v }
        Write-Host '  Campo obrigatório.' -ForegroundColor Yellow
    }
}
function Ts-Escape([string]$v) { return ($v -replace '\\', '\\' -replace '"', '\"') }

$idSubject = 'Legal: dados de identificação do prestador'
# Padrões só com ASCII para procurar os commits no histórico
$fixGrep = 'calculadas a partir das tabelas de refer'
$idGrep = 'Legal: dados de identifica'
function Has-Commit([string]$pattern) {
    return [bool](Run-Git $fab @('log', '--format=%H', '-n', '1', '--fixed-strings', "--grep=$pattern"))
}

Write-Host ''
Write-Host '=== Publicar alterações: fabiole + movequi ===' -ForegroundColor Cyan
Write-Host ''

# --- Verificações iniciais ---------------------------------------------------
if (-not (Get-Command git -ErrorAction SilentlyContinue)) { throw 'O git não está instalado ou não está no PATH.' }
if (-not (Test-Path (Join-Path $fab '.git'))) { throw "Não encontrei o repositório fabiole em $fab" }
$hasMq = Test-Path (Join-Path $mq '.git')
if (-not $hasMq) { Write-Host "Aviso: não encontrei o repositório movequi em $mq (será ignorado)." -ForegroundColor Yellow }

$dirty = Run-Git $fab @('status', '--porcelain', '--untracked-files=no')
if ($dirty) { throw "O fabiole tem alterações por fazer commit. Faz commit ou stash primeiro:`n$($dirty -join "`n")" }

# --- Dados legais --------------------------------------------------------------
Write-Host 'Dados de quem presta e fatura os serviços (aparecem nas páginas legais e no rodapé).'
Write-Host 'Deixa o nome vazio para publicar agora só a correção das avaliações.' -ForegroundColor DarkGray
$titular = (Read-Host 'Nome legal completo ou firma').Trim()
$legal = [bool]$titular
if ($legal) {
    $nif = Ask-Nif 'NIF'
    $morada = Ask-Required 'Morada geográfica completa (rua, n.º, código postal, localidade)'
    $forma = (Read-Host 'Forma jurídica [Enter = Trabalhador independente (empresário em nome individual)]').Trim()
    if (-not $forma) { $forma = 'Trabalhador independente (empresário em nome individual)' }
    $titulo = (Read-Host 'Título profissional, ex.: TPTEF n.º 12345, emitido pelo IPDJ [Enter = não mostrar]').Trim()
    Write-Host 'IVA nos serviços aos clientes particulares:'
    Write-Host '  1) Preços incluem IVA à taxa legal'
    Write-Host '  2) Isento de IVA (art. 53.º do CIVA)'
    Write-Host '  Enter) Não mostrar (fica "indicado na proposta")'
    $ivaOpt = (Read-Host 'Opção').Trim()
    $iva = switch ($ivaOpt) {
        '1' { 'Os preços indicados incluem IVA à taxa legal em vigor.' }
        '2' { 'Serviços isentos de IVA nos termos do artigo 53.º do Código do IVA.' }
        default { '' }
    }

    $mqTitular = $titular; $mqNif = $nif; $mqMorada = $morada; $mqTitulo = $titulo
    if ($hasMq) {
        $same = (Read-Host 'A Movequi é faturada pela mesma pessoa/entidade? (S/n)').Trim().ToLower()
        if ($same -eq 'n') {
            $mqTitular = Ask-Required 'Movequi - nome legal completo ou firma'
            $mqNif = Ask-Nif 'Movequi - NIF'
            $mqMorada = Ask-Required 'Movequi - morada'
            $mqTitulo = (Read-Host 'Movequi - título profissional [Enter = não mostrar]').Trim()
        }
    }

    Write-Host ''
    Write-Host 'Resumo:' -ForegroundColor Cyan
    Write-Host "  Titular: $titular | NIF: $nif"
    Write-Host "  Morada:  $morada"
    Write-Host "  Forma:   $forma"
    Write-Host "  Título:  $(if ($titulo) { $titulo } else { '(não mostrar)' })"
    Write-Host "  IVA:     $(if ($iva) { $iva } else { '(indicado na proposta)' })"
    if ($hasMq -and $mqTitular -ne $titular) { Write-Host "  Movequi: $mqTitular | NIF $mqNif | $mqMorada" }
    $ok = (Read-Host 'Está tudo certo? (s/N)').Trim().ToLower()
    if ($ok -ne 's') { throw 'Cancelado. Nada foi alterado.' }
}

# --- fabiole: aplicar commits ------------------------------------------------------
Write-Host ''
Write-Host '[fabiole] A atualizar a partir do GitHub...' -ForegroundColor Cyan
Run-Git $fab @('fetch', '-q', 'origin') | Out-Null
$alreadyApplied = Has-Commit $fixGrep

if (-not $alreadyApplied) {
    $head = Run-Git $fab @('rev-parse', 'HEAD')
    $origin = Run-Git $fab @('rev-parse', 'origin/main')
    if ($head -ne $origin) {
        if (Git-Ok $fab @('diff', '--quiet', 'HEAD', 'origin/main')) {
            # Mesmo conteúdo, histórico diferente (ex.: commit --amend que nunca foi enviado)
            Write-Host '[fabiole] O main local tem o mesmo conteúdo que o GitHub; alinho com origin/main.'
            Run-Git $fab @('reset', '-q', '--keep', 'origin/main') | Out-Null
        } elseif (Git-Ok $fab @('merge-base', '--is-ancestor', 'HEAD', 'origin/main')) {
            Run-Git $fab @('merge', '-q', '--ff-only', 'origin/main') | Out-Null
        } else {
            throw "[fabiole] O main local tem commits que não estão no GitHub (git log origin/main..main). Resolve isso primeiro."
        }
    }
    $patches = Get-ChildItem $patchDir -Filter '*.patch' | Sort-Object Name | ForEach-Object { $_.FullName }
    if (-not $patches) { throw "Não encontrei patches em $patchDir" }
    Write-Host "[fabiole] A aplicar $($patches.Count) commits..."
    $code = Show-Git $fab (@('am', '--3way', '--keep-non-patch') + @($patches))
    if ($code -ne 0) {
        Git-Ok $fab @('am', '--abort') | Out-Null
        throw '[fabiole] git am falhou; nada foi aplicado. Envia-me o erro acima.'
    }
} else {
    Write-Host '[fabiole] Os commits já estavam aplicados.'
}

$fixSha = Run-Git $fab @('log', '--format=%H', '-n', '1', '--fixed-strings', "--grep=$fixGrep")

if ($legal) {
    if (-not (Has-Commit $idGrep)) {
        $cfg = Join-Path $fab 'src\lib\legal\config.ts'
        $t = [IO.File]::ReadAllText($cfg, [Text.Encoding]::UTF8)
        $t = $t.Replace('"__TITULAR__"', '"' + (Ts-Escape $titular) + '"')
        $t = $t.Replace('"__NIF__"', '"' + $nif + '"')
        $t = $t.Replace('"__MORADA__"', '"' + (Ts-Escape $morada) + '"')
        $t = $t.Replace('"__FORMA_JURIDICA__"', '"' + (Ts-Escape $forma) + '"')
        $t = $t.Replace('"__TITULO_PROFISSIONAL__"', '"' + (Ts-Escape $titulo) + '"')
        $t = $t.Replace('"__REGIME_IVA__"', '"' + (Ts-Escape $iva) + '"')
        [IO.File]::WriteAllText($cfg, $t, $utf8)
        Run-Git $fab @('add', '--', 'src/lib/legal/config.ts') | Out-Null
        Commit-File $fab "$idSubject`n`nPreenche nome legal, NIF, morada, forma jurídica, título profissional e regime de IVA usados nas páginas legais e no rodapé.`n`nCo-Authored-By: Claude Opus 5.5 <noreply@anthropic.com>`nClaude-Session: https://claude.ai/code/session_0113n5gJ8VUXfyAzgq9fwVjM"
    }
    Write-Host '[fabiole] A enviar para o GitHub (o Vercel faz o deploy)...' -ForegroundColor Cyan
    if ((Show-Git $fab @('push', 'origin', 'main')) -ne 0) { throw '[fabiole] git push falhou.' }
} else {
    Write-Host '[fabiole] A enviar só a correção das avaliações (o Vercel faz o deploy)...' -ForegroundColor Cyan
    if (-not $fixSha) { throw '[fabiole] Não encontrei o commit da correção.' }
    if ((Show-Git $fab @('push', 'origin', "${fixSha}:refs/heads/main")) -ne 0) { throw '[fabiole] git push falhou.' }
    Write-Host '[fabiole] As páginas legais ficaram em commits locais (não enviados). Volta a correr este script com os dados para as publicar.' -ForegroundColor Yellow
}

# --- movequi ----------------------------------------------------------------------
if ($hasMq) {
    if ($legal) {
        Write-Host ''
        Write-Host '[movequi] A preencher os dados e a fazer commit...' -ForegroundColor Cyan
        $enc = { param($v) [System.Net.WebUtility]::HtmlEncode($v) }
        $files = Get-ChildItem (Join-Path $mq 'public') -Filter '*.html'
        foreach ($f in $files) {
            $t = [IO.File]::ReadAllText($f.FullName, [Text.Encoding]::UTF8)
            $orig = $t
            $t = $t.Replace('__TITULAR__', (& $enc $mqTitular)).Replace('__NIF__', $mqNif).Replace('__MORADA__', (& $enc $mqMorada))
            if ($mqTitulo) {
                $t = $t.Replace('__TITULO_PROFISSIONAL__', (& $enc $mqTitulo))
            } else {
                $t = [regex]::Replace($t, '<li data-campo="titulo">.*?</li>', '')
            }
            if ($t -ne $orig) { [IO.File]::WriteAllText($f.FullName, $t, $utf8) }
        }
        $left = Select-String -Path (Join-Path $mq 'public\*.html') -Pattern '__[A-Z_]+__' -List
        if ($left) { throw "[movequi] Ainda há campos por preencher: $($left.Path -join ', ')" }
        Run-Git $mq @('add', '--', 'README.md', 'public') | Out-Null
        if (-not (Git-Ok $mq @('diff', '--cached', '--quiet'))) {
            Commit-File $mq "Legal: aviso legal, privacidade, cookies e condições de utilização`n`n- Novas páginas aviso-legal, cookies e condicoes-utilizacao; política de privacidade reescrita com responsável, fundamentos, destinatários, transferências, prazos e direitos.`n- Rodapé com ligações legais e identificação do titular em todas as páginas.`n- Formulário: aviso de finalidade e de não enviar dados de saúde; nota 'Chamada para rede móvel nacional' junto ao telefone.`n`nCo-Authored-By: Claude Opus 5.5 <noreply@anthropic.com>`nClaude-Session: https://claude.ai/code/session_0113n5gJ8VUXfyAzgq9fwVjM"
        }
        Write-Host '[movequi] A enviar para o GitHub (o Vercel faz o deploy)...' -ForegroundColor Cyan
        if ((Show-Git $mq @('push', 'origin', 'main')) -ne 0) { throw '[movequi] git push falhou.' }
    } else {
        Write-Host '[movequi] Sem dados legais: as alterações ficam no disco, sem commit.' -ForegroundColor Yellow
    }
}

# --- Limpeza ---------------------------------------------------------------------
if ($legal) {
    Remove-Item $patchDir -Recurse -Force -ErrorAction SilentlyContinue
    Remove-Item $PSCommandPath -Force -ErrorAction SilentlyContinue
}
Write-Host ''
Write-Host 'Concluído. Acompanha os deploys no Vercel.' -ForegroundColor Green
