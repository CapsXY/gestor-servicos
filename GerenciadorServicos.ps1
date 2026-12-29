#Requires -Version 5.1
<#
  Gerenciador de Serviços - lista serviços de terceiros (fora do Windows),
  permite iniciar, parar, desabilitar, alterar inicialização e restaurar o original.
  Serviços do Windows, do Windows Defender e do Kaspersky ficam de fora e não podem ser alterados.

  Uso:  GerenciadorServicos.ps1            -> abre a janela (pede administrador)
        GerenciadorServicos.ps1 -ListOnly  -> só imprime a lista no console (sem alterar nada)
#>
param([switch]$ListOnly)

$ErrorActionPreference = 'Stop'

# ------------------------------------------------------------------ elevação
$isAdmin = ([Security.Principal.WindowsPrincipal][Security.Principal.WindowsIdentity]::GetCurrent()).IsInRole(
    [Security.Principal.WindowsBuiltInRole]::Administrator)
if (-not $isAdmin -and -not $ListOnly) {
    Start-Process powershell.exe -Verb RunAs -ArgumentList "-NoProfile -ExecutionPolicy Bypass -WindowStyle Hidden -File `"$PSCommandPath`""
    exit
}

# ------------------------------------------------------------------ proteções
# Nunca listados nem alterados, mesmo que o executável esteja fora de C:\Windows
$ProtectedNames = @(
    'WinDefend', 'WdNisSvc', 'Sense', 'MDCoreSvc', 'mpssvc', 'SecurityHealthService',
    'wscsvc', 'BFE', 'EventLog', 'RpcSs', 'TrustedInstaller'
)
# Kaspersky (avp, kpm, klif, klnagent...) e Windows Defender
$ProtectedPattern = 'kaspersky|^avp|^kpm|^klif|^kl\w*svc|klnagent|\\windows defender\\|\\microsoft\\windows defender'

$WinDir = $env:windir.ToLower().TrimEnd('\') + '\'

$DataDir    = Join-Path $env:LOCALAPPDATA 'GerenciadorServicos'
$BackupFile = Join-Path $DataDir 'backup-original.json'
$LogFile    = Join-Path $DataDir 'log.txt'
$script:Backup = @{}

# ------------------------------------------------------------------ utilidades
function Get-ExePath([string]$pathName) {
    if (-not $pathName) { return '' }
    $p = [Environment]::ExpandEnvironmentVariables($pathName.Trim())
    if ($p.StartsWith('"')) { return $p.Split('"')[1] }
    if ($p -match '^(.+?\.exe)') { return $Matches[1] }
    return ($p -split ' ')[0]
}

# Mapeamento revisado em 2026-11-22. Regra do usuário: o que está Automático hoje é importante.
# Retorna @(Categoria, Importância, Sugestão). A ordem importa: regras específicas antes das genéricas.
$KeepAuto = 'Manter Automático'
function Get-Hint([string]$text, [string]$scMode) {
    # \b e (?![a-z]) evitam casar no meio de outra palavra (ex.: "Technologies", "Original", "Epicor")
    switch -Regex ($text) {
        # --- Importantes: estão Automáticos e devem continuar assim
        'Claude|Cowork'                              { return @('Claude', 'Importante', $KeepAuto) }
        'FrameView|FvSvc'                            { return @('NVIDIA FrameView (FPS)', 'Opcional', 'Manual') }
        'NVIDIA|NvContainer|NvDisplay'               { return @('NVIDIA (driver/painel)', 'Importante', $KeepAuto) }
        'OnScreen'                                   { return @('Monitor LG', 'Importante', $KeepAuto) }
        'TeamViewer|AnyDesk|StarDesk|RustDesk'       { return @('Acesso remoto', 'Importante', $KeepAuto) }
        'DellConnectedServiceDelivery'               { return @('Dell', 'Opcional', 'Manual') }
        '\bDell|SupportAssist'                       { return @('Dell (drivers/BIOS)', 'Importante', $KeepAuto) }
        'GamingServices|GameInput'                   { return @('Xbox / Game Pass', 'Importante', $KeepAuto) }
        '\bWSL'                                      { return @('Dev (WSL)', 'Importante', $KeepAuto) }
        'Opdg|Data Gateway Updater'                  { return @('Power BI Gateway', 'Importante', $KeepAuto) }
        # --- Opcionais: ficam em Manual e o próprio app inicia quando precisa
        'PBIEgw|EnterpriseGateway'                   { return @('Power BI Gateway', 'Opcional', 'Manual (Auto se usar atualização agendada)') }
        'Docker'                                     { return @('Dev (Docker)', 'Opcional', 'Manual') }
        'Parsec'                                     { return @('Acesso remoto (Parsec)', 'Opcional', 'Manual') }
        'XboxService'                                { return @('Xbox (controle)', 'Opcional', 'Manual') }
        'ClickToRun'                                 { return @('Office', 'Opcional', 'Manual') }
        '\bSteam|Battle\.net|battlenet|GalaxyClient|GalaxyCommunication|\bGOG\b|(?-i:\bEpic(?![a-z]))|Rockstar|Ubisoft|\bUpc\b|EasyAntiCheat|BattlEye|\bEA app|(?-i:\bOrigin(?![a-z]))'
                                                     { return @('Launcher de jogos', 'Opcional', 'Manual') }
        'Discord'                                    { return @('Discord', 'Opcional', 'Manual') }
        'OneDrive|FileSyncHelper'                    { return @('OneDrive', 'Opcional', 'Manual') }
        'ElevationService'                           { return @('Navegador', 'Opcional', 'Manual') }
        'LGHUB|(?-i:\b[Ll]ogi(?![a-z]))|Logitech|OptionsPlus' { return @('Logitech (atualizador)', 'Opcional', 'Manual') }
        'edgeupdate|GoogleUpdater|gupdate|Update|Updater' { return @('Atualizador', 'Opcional', 'Manual') }
        'WMPNetworkSvc'                              { return @('Windows Media Player', 'Dispensável', 'Desabilitar se não usa') }
    }
    # Serviço novo/desconhecido: segue a regra do usuário
    if ($scMode -in 'auto', 'delayed-auto') { return @('', 'Importante', $KeepAuto) }
    return @('', 'Opcional', 'Manual')
}

function Write-Log([string]$msg) {
    try {
        New-Item -ItemType Directory -Force $DataDir | Out-Null
        Add-Content -Path $LogFile -Value ("{0:yyyy-MM-dd HH:mm:ss}  {1}" -f (Get-Date), $msg) -Encoding UTF8
    } catch { }
}

function Test-Protected($s) {
    # $s: instância de Win32_Service
    $exe = Get-ExePath $s.PathName
    return ($exe.ToLower().StartsWith($WinDir) -or $ProtectedNames -contains $s.Name -or
        "$($s.Name) $($s.DisplayName) $exe" -match $ProtectedPattern)
}

function Get-ManagedServices {
    $mem = @{}
    Get-Process | ForEach-Object { $mem[[int]$_.Id] = $_.WorkingSet64 }

    foreach ($s in Get-CimInstance Win32_Service) {
        $exe = Get-ExePath $s.PathName
        if (-not $exe) { continue }
        if (Test-Protected $s) { continue }

        $scMode = switch ($s.StartMode) {
            'Auto'     { if ($s.DelayedAutoStart) { 'delayed-auto' } else { 'auto' } }
            'Manual'   { 'demand' }
            'Disabled' { 'disabled' }
            default    { $s.StartMode.ToLower() }
        }
        $ram = 0
        if ($s.State -eq 'Running' -and $s.ProcessId -gt 0 -and $mem.ContainsKey([int]$s.ProcessId)) {
            $ram = [int][math]::Round($mem[[int]$s.ProcessId] / 1MB)
        }
        $hint = Get-Hint "$($s.Name) $($s.DisplayName) $exe" $scMode

        [pscustomobject]@{
            Nome      = $s.Name
            Exibicao  = $s.DisplayName
            Estado    = switch ($s.State) { 'Running' { 'Em execução' } 'Stopped' { 'Parado' } default { $s.State } }
            Inicio    = ConvertTo-ModeLabel $scMode
            RamMB     = $ram
            Categoria = $hint[0]
            Importancia = $hint[1]
            Sugestao  = $hint[2]
            Caminho   = $exe
            ScMode    = $scMode
            ProcId    = [int]$s.ProcessId
        }
    }
}

function ConvertTo-ModeLabel([string]$scMode) {
    switch ($scMode) {
        'auto'         { 'Automático' }
        'delayed-auto' { 'Automático (atrasado)' }
        'demand'       { 'Manual' }
        'disabled'     { 'Desabilitado' }
        default        { $scMode }
    }
}

function Update-Backup($services) {
    $bk = @{}
    if (Test-Path $BackupFile) {
        (Get-Content $BackupFile -Raw -Encoding UTF8 | ConvertFrom-Json).PSObject.Properties |
            ForEach-Object { $bk[$_.Name] = $_.Value }
    }
    $changed = $false
    foreach ($s in $services) {
        if (-not $bk.ContainsKey($s.Nome)) {
            $bk[$s.Nome] = [pscustomobject]@{ Inicio = $s.ScMode; EmExecucao = ($s.Estado -eq 'Em execução') }
            $changed = $true
        }
    }
    if ($changed) {
        New-Item -ItemType Directory -Force $DataDir | Out-Null
        $bk | ConvertTo-Json | Set-Content $BackupFile -Encoding UTF8
    }
    $script:Backup = $bk
}

function Assert-Allowed([string]$name) {
    # Checagem dupla: mesmo que algo escape da lista, nunca mexe em serviço protegido
    $s = Get-CimInstance Win32_Service -Filter "Name='$($name -replace "'", "''")'"
    if (-not $s) { throw 'serviço não encontrado' }
    if (Test-Protected $s) { throw 'serviço protegido (Windows/Kaspersky) - operação bloqueada' }
    return $s
}

function Stop-ManagedService([string]$name) {
    # -Force para também os dependentes (diretos e indiretos): bloqueia se algum ativo for protegido
    $blocked = @()
    $seen = @{ $name = $true }
    $queue = New-Object System.Collections.Queue
    $queue.Enqueue($name)
    while ($queue.Count -gt 0) {
        foreach ($d in (Get-Service -Name $queue.Dequeue() -ErrorAction Stop).DependentServices) {
            if ($seen.ContainsKey($d.Name)) { continue }
            $seen[$d.Name] = $true
            $queue.Enqueue($d.Name)
            if ($d.Status -eq 'Stopped') { continue }
            $dep = Get-CimInstance Win32_Service -Filter "Name='$($d.Name -replace "'", "''")'"
            # Se não der para identificar o dependente, bloqueia por segurança
            if (-not $dep -or (Test-Protected $dep)) { $blocked += $d.Name }
        }
    }
    if ($blocked) {
        throw "parar este serviço também pararia serviço(s) protegido(s): $($blocked -join ', ') - operação bloqueada"
    }
    Stop-Service -Name $name -Force -ErrorAction Stop
}

function Set-StartMode([string]$name, [string]$scMode) {
    $out = & sc.exe config $name start= $scMode 2>&1
    if ($LASTEXITCODE -ne 0) { throw (($out | Out-String).Trim() -replace '\s+', ' ') }
}

function Restore-Original($s) {
    if (-not $script:Backup.ContainsKey($s.Name)) { throw 'sem registro do estado original' }
    $orig = $script:Backup[$s.Name]
    if ($orig -is [string]) {
        # Backup antigo só guardava a inicialização: supõe que os automáticos estavam em execução
        $orig = [pscustomobject]@{ Inicio = $orig; EmExecucao = ($orig -in 'auto', 'delayed-auto') }
    }
    Set-StartMode $s.Name $orig.Inicio
    # Só religa o que estava em execução; não para o que hoje está rodando
    if ($orig.EmExecucao -and $orig.Inicio -ne 'disabled' -and $s.State -eq 'Stopped') {
        try { Start-Service -Name $s.Name -ErrorAction Stop }
        catch { throw "inicialização restaurada, mas o serviço não iniciou: $($_.Exception.Message)" }
    }
}

# ------------------------------------------------------------------ modo console
if ($ListOnly) {
    $list = @(Get-ManagedServices | Sort-Object RamMB -Descending)
    $list | Format-Table Nome, Estado, Inicio, RamMB, Categoria, Importancia, Sugestao -AutoSize | Out-String -Width 220
    "{0} serviços listados." -f $list.Count
    exit
}

# ------------------------------------------------------------------ interface
Add-Type -AssemblyName System.Windows.Forms, System.Drawing
[System.Windows.Forms.Application]::EnableVisualStyles()

# Qualquer erro inesperado aparece numa caixa de mensagem (o console fica oculto)
trap {
    Write-Log "ERRO FATAL: $($_.Exception.Message) @ linha $($_.InvocationInfo.ScriptLineNumber)"
    [void][System.Windows.Forms.MessageBox]::Show(
        "Erro: $($_.Exception.Message)`n`nLinha $($_.InvocationInfo.ScriptLineNumber)`n`nDetalhes em: $LogFile",
        'Gerenciador de Serviços', 'OK', 'Error')
    exit 1
}
function New-Pad([int]$l, [int]$t, [int]$r, [int]$b) { New-Object System.Windows.Forms.Padding($l, $t, $r, $b) }

$table = New-Object System.Data.DataTable
foreach ($c in 'Nome', 'Exibicao', 'Estado', 'Inicio') { [void]$table.Columns.Add($c, [string]) }
[void]$table.Columns.Add('RamMB', [int])
foreach ($c in 'Categoria', 'Importancia', 'Sugestao', 'Caminho', 'ScMode') { [void]$table.Columns.Add($c, [string]) }
$table.DefaultView.Sort = 'RamMB DESC'

$font = New-Object System.Drawing.Font('Segoe UI', 9)

$form = New-Object System.Windows.Forms.Form
$form.Text = 'Gerenciador de Serviços'
$form.Size = New-Object System.Drawing.Size(1250, 680)
$form.MinimumSize = New-Object System.Drawing.Size(900, 400)
$form.StartPosition = 'CenterScreen'
$form.Font = $font
$form.AutoScaleMode = 'Dpi'

# grade (adicionada primeiro para ocupar o espaço restante)
$grid = New-Object System.Windows.Forms.DataGridView
$grid.Dock = 'Fill'
$grid.ReadOnly = $true
$grid.AllowUserToAddRows = $false
$grid.AllowUserToDeleteRows = $false
$grid.AllowUserToResizeRows = $false
$grid.SelectionMode = 'FullRowSelect'
$grid.MultiSelect = $true
$grid.RowHeadersVisible = $false
$grid.AutoSizeColumnsMode = 'Fill'
$grid.BackgroundColor = [System.Drawing.SystemColors]::Window
$grid.BorderStyle = 'None'
$grid.AutoGenerateColumns = $false

$headers = [ordered]@{
    Nome = @('Serviço', 14); Exibicao = @('Nome de exibição', 22); Estado = @('Estado', 9); Inicio = @('Inicialização', 11)
    RamMB = @('RAM (MB)', 7); Categoria = @('Categoria', 12); Importancia = @('Importância', 8); Sugestao = @('Sugestão', 12)
    Caminho = @('Executável', 22)
}
foreach ($k in $headers.Keys) {
    $col = New-Object System.Windows.Forms.DataGridViewTextBoxColumn
    $col.Name = $k
    $col.DataPropertyName = $k
    $col.HeaderText = $headers[$k][0]
    $col.FillWeight = $headers[$k][1]
    $col.SortMode = 'Automatic'
    [void]$grid.Columns.Add($col)
}
$grid.Columns['RamMB'].DefaultCellStyle.Alignment = 'MiddleRight'
$grid.DataSource = $table.DefaultView
$form.Controls.Add($grid)

$grid.Add_CellFormatting({
    param($sender, $e)
    $row = $grid.Rows[$e.RowIndex]
    $estado = $row.Cells['Estado'].Value
    $inicio = $row.Cells['Inicio'].Value
    if ($inicio -eq 'Desabilitado') {
        $e.CellStyle.ForeColor = [System.Drawing.Color]::Gray
    } elseif ($estado -eq 'Em execução') {
        $e.CellStyle.ForeColor = [System.Drawing.Color]::FromArgb(0, 110, 40)
    }
})

# barra superior: filtro
$top = New-Object System.Windows.Forms.FlowLayoutPanel
$top.Dock = 'Top'; $top.Height = 38; $top.Padding = '6,6,6,0'
$lbl = New-Object System.Windows.Forms.Label
$lbl.Text = 'Filtrar:'; $lbl.AutoSize = $true; $lbl.Margin = '0,6,4,0'
$txtFilter = New-Object System.Windows.Forms.TextBox
$txtFilter.Width = 260
$chkRunning = New-Object System.Windows.Forms.CheckBox
$chkRunning.Text = 'Só em execução'; $chkRunning.AutoSize = $true; $chkRunning.Margin = '16,4,0,0'
$top.Controls.AddRange(@($lbl, $txtFilter, $chkRunning))
$form.Controls.Add($top)

# barra inferior: botões
$bottom = New-Object System.Windows.Forms.FlowLayoutPanel
$bottom.Dock = 'Bottom'; $bottom.Height = 46; $bottom.Padding = '6,6,6,6'
function New-Button([string]$text, [int]$width = 120) {
    $b = New-Object System.Windows.Forms.Button
    $b.Text = $text; $b.Width = $width; $b.Height = 30
    $bottom.Controls.Add($b)
    return $b
}
$btnStart    = New-Button 'Iniciar'
$btnStop     = New-Button 'Parar'
$btnDisable  = New-Button 'Desabilitar'
$btnManual   = New-Button 'Manual'
$btnAuto     = New-Button 'Automático'
$btnRestore  = New-Button 'Restaurar original' 140
$btnRefresh  = New-Button 'Atualizar'
$btnFolder   = New-Button 'Abrir backup/log' 130
$form.Controls.Add($bottom)

$status = New-Object System.Windows.Forms.StatusStrip
$statusLbl = New-Object System.Windows.Forms.ToolStripStatusLabel
$statusLbl.Spring = $true; $statusLbl.TextAlign = 'MiddleLeft'
[void]$status.Items.Add($statusLbl)
$form.Controls.Add($status)

$tip = New-Object System.Windows.Forms.ToolTip
$tip.SetToolTip($btnStart,   'Inicia o serviço. Se estiver desabilitado, muda para Manual antes.')
$tip.SetToolTip($btnStop,    'Para o serviço agora (volta no próximo boot se estiver Automático).')
$tip.SetToolTip($btnDisable, 'Para o serviço e impede que ele inicie.')
$tip.SetToolTip($btnManual,  'Não inicia com o Windows, mas pode ser iniciado por um app quando necessário.')
$tip.SetToolTip($btnAuto,    'Inicia junto com o Windows.')
$tip.SetToolTip($btnRestore, 'Volta a inicialização ao estado da primeira vez que este programa viu o serviço e o inicia, se estava em execução.')

# ------------------------------------------------------------------ lógica da interface
function Update-Filter {
    $parts = @()
    $t = $txtFilter.Text.Trim()
    if ($t) {
        $esc = ($t -replace "'", "''") -replace '([\[\]\*%])', '[$1]'
        $parts += "(Nome LIKE '%$esc%' OR Exibicao LIKE '%$esc%' OR Categoria LIKE '%$esc%' OR Importancia LIKE '%$esc%' OR Caminho LIKE '%$esc%')"
    }
    if ($chkRunning.Checked) { $parts += "Estado = 'Em execução'" }
    $table.DefaultView.RowFilter = ($parts -join ' AND ')
    Update-Status
}

function Update-Status([string]$extra = '') {
    $visible = $table.DefaultView.Count
    $running = 0; $ram = 0
    foreach ($r in $table.DefaultView) {
        if ($r['Estado'] -eq 'Em execução') { $running++; $ram += [int]$r['RamMB'] }
    }
    $msg = "{0} serviços listados  |  {1} em execução  |  {2:N0} MB de RAM" -f $visible, $running, $ram
    if ($extra) { $msg = "$extra   —   $msg" }
    $statusLbl.Text = $msg
}

function Update-Grid {
    $selected = @($grid.SelectedRows | ForEach-Object { $_.Cells['Nome'].Value })
    $first = $grid.FirstDisplayedScrollingRowIndex
    $services = @(Get-ManagedServices)
    Update-Backup $services
    $table.BeginLoadData(); $table.Clear()
    foreach ($s in $services) {
        [void]$table.Rows.Add($s.Nome, $s.Exibicao, $s.Estado, $s.Inicio, $s.RamMB, $s.Categoria, $s.Importancia, $s.Sugestao, $s.Caminho, $s.ScMode)
    }
    $table.EndLoadData()
    $grid.ClearSelection()
    foreach ($row in $grid.Rows) { if ($selected -contains $row.Cells['Nome'].Value) { $row.Selected = $true } }
    if ($first -ge 0 -and $first -lt $grid.RowCount) { $grid.FirstDisplayedScrollingRowIndex = $first }
    Update-Status
}

function Invoke-OnSelected([string]$verb, [scriptblock]$action, [string]$confirm = '') {
    $names = @($grid.SelectedRows | ForEach-Object { $_.Cells['Nome'].Value })
    if ($names.Count -eq 0) {
        [void][System.Windows.Forms.MessageBox]::Show('Selecione um ou mais serviços na lista.', $verb)
        return
    }
    if ($confirm) {
        $q = "$confirm`n`n" + ($names -join "`n")
        $r = [System.Windows.Forms.MessageBox]::Show($q, $verb, 'YesNo', 'Question')
        if ($r -ne 'Yes') { return }
    }
    $form.Cursor = 'WaitCursor'
    $form.Enabled = $false
    $errors = @(); $ok = 0
    foreach ($n in $names) {
        $statusLbl.Text = "$verb  $n ..."; $form.Refresh()
        try {
            $svc = Assert-Allowed $n
            & $action $svc
            Write-Log "$verb  $n  OK"
            $ok++
        } catch {
            $errors += "${n}: $($_.Exception.Message)"
            Write-Log "$verb  $n  ERRO: $($_.Exception.Message)"
        }
    }
    $form.Enabled = $true
    $form.Cursor = 'Default'
    Update-Grid
    Update-Status "$verb`: $ok ok, $($errors.Count) com erro"
    if ($errors) {
        [void][System.Windows.Forms.MessageBox]::Show(($errors -join "`n`n"), "$verb - falhas", 'OK', 'Warning')
    }
}

$btnStart.Add_Click({
    Invoke-OnSelected 'Iniciar' {
        param($s)
        if ($s.StartMode -eq 'Disabled') { Set-StartMode $s.Name 'demand' }
        Start-Service -Name $s.Name -ErrorAction Stop
    }
})
$btnStop.Add_Click({
    Invoke-OnSelected 'Parar' { param($s) Stop-ManagedService $s.Name }
})
$btnDisable.Add_Click({
    Invoke-OnSelected 'Desabilitar' {
        param($s)
        if ($s.State -eq 'Running') { Stop-ManagedService $s.Name }
        Set-StartMode $s.Name 'disabled'
    } 'Parar e desabilitar estes serviços? (dá para desfazer com "Restaurar original")'
})
$btnManual.Add_Click({
    Invoke-OnSelected 'Manual' { param($s) Set-StartMode $s.Name 'demand' }
})
$btnAuto.Add_Click({
    Invoke-OnSelected 'Automático' { param($s) Set-StartMode $s.Name 'auto' }
})
$btnRestore.Add_Click({
    Invoke-OnSelected 'Restaurar' { param($s) Restore-Original $s } `
        'Restaurar a inicialização original destes serviços e iniciar os que estavam em execução?'
})
$btnRefresh.Add_Click({ Update-Grid })
$btnFolder.Add_Click({
    New-Item -ItemType Directory -Force $DataDir | Out-Null
    Start-Process explorer.exe $DataDir
})
$txtFilter.Add_TextChanged({ Update-Filter })
$chkRunning.Add_CheckedChanged({ Update-Filter })
$form.KeyPreview = $true   # a janela recebe o F5 mesmo com o foco na lista
$form.Add_KeyDown({ param($sender, $e) if ($e.KeyCode -eq 'F5') { Update-Grid } })

$form.Add_Shown({
    $form.Cursor = 'WaitCursor'
    Update-Grid
    $form.Cursor = 'Default'
    $txtFilter.Focus()
})

[void]$form.ShowDialog()
