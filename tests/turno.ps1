#requires -Version 5.1
<#
  turno.ps1 - La lista de herramientas y la nota de sistema son las mismas en
  toda la charla (sin modelo).

  El servidor local reaprovecha lo que ya leyo mientras el principio de la
  peticion no cambie, y la plantilla de Gemma 4 escribe las herramientas antes
  de la conversacion: si la lista cambia de un turno a otro, se relee la charla
  entera. Aqui pasa el Invoke-AITurn REAL de bin\ai.ps1 con un modelo de
  mentira que contesta lo que dice un guion, y se mira lo que se le manda.
#>
param([string]$Raiz = (Split-Path -Parent $PSScriptRoot))
$ErrorActionPreference = 'Stop'
[Console]::OutputEncoding = [Text.Encoding]::UTF8
$root = $Raiz
foreach ($l in 'providers', 'web', 'equipo', 'documentos', 'core', 'ui', 'comandos', 'consultas', 'preferencias') { . (Join-Path $root "lib\$l.ps1") }
foreach ($k in @($AI_COLOR.Keys)) { $AI_COLOR[$k] = '' }
$ast = [System.Management.Automation.Language.Parser]::ParseFile((Join-Path $root 'bin\ai.ps1'), [ref]$null, [ref]$null)
foreach ($f in 'Get-AITurnMessages', 'Invoke-AITurn', 'Get-AIDocsEstado') {
    $d = $ast.Find({ param($x) $x -is [System.Management.Automation.Language.FunctionDefinitionAst] -and $x.Name -eq $f }, $true)
    . ([scriptblock]::Create($d.Extent.Text))
}
$mal = 0; $n = 0
function Ver([string]$que, [bool]$ok, $extra = '') { $script:n++; if ($ok) { Write-Output "  ok   $que" } else { $script:mal++; Write-Output "  MAL  $que  $extra" } }

# ---- lo de fuera, de mentira ------------------------------------------------
$script:Notas = New-Object System.Collections.Generic.List[string]
function Write-AINote { param([string]$Text, [int]$PrefixWidth = 0, [switch]$Reprefix) $script:Notas.Add($Text) }
function Test-AIInternet { return $true }
function Write-AIError { param([string]$Text) $script:Notas.Add("ERROR $Text") }
$script:Busquedas = 0; $script:Lecturas = 0; $script:Corridas = 0
function Invoke-AIWebSearch {
    param([string]$Query, [int]$Pages = 2, [int]$CharsPerPage = 1800, [double]$Holgura = 1)
    $script:Busquedas++
    [pscustomobject]@{ Text = "RESULTADOS de $Query"; Sources = @('https://ejemplo.test/a') }
}
function Get-AIEquipoText {
    param([string[]]$Grupos, [switch]$Reloj, [switch]$ParaModelo)
    $script:Lecturas++
    [pscustomobject]@{ Text = 'DATOS-EQUIPO ' + ($Grupos -join ','); Leidos = $Grupos; Fallidos = @() }
}
function Invoke-AIComandoGuardado { param($Comando) $script:Corridas++; [pscustomobject]@{ ParaModelo = "SALIDA de $($Comando.Nombre)" } }
function Get-AIHolgura { param($Provider, [string]$Model) return 1.0 }

# El modelo: contesta lo siguiente del guion (sin guion, texto) y apunta lo
# que le mandaron. Cada paso del guion es el nombre de una herramienta que
# "pide" (con sus argumentos tras un espacio) o '' para contestar con texto.
$script:Guion = @(); $script:Vistas = New-Object System.Collections.Generic.List[object]
function Invoke-AIChat {
    param([hashtable]$Provider, [array]$Messages, [string]$Model, [double]$Temperature = 0.7, [scriptblock]$OnToken, [switch]$NoStream, [int]$TimeoutSec = 30, [array]$Tools)
    $ult = $Messages[$Messages.Count - 1]
    $usr = @($Messages | Where-Object { $_.role -eq 'user' })
    $script:Vistas.Add(@{ Herr = (@($Tools | ForEach-Object { $_.function.name }) -join ','); Sis = [string]$Messages[0].content
                          Ultimo = [string]$ult.content; Rol = [string]$ult.role; Usuario = [string]$usr[$usr.Count - 1].content
                          N = $Messages.Count; Primero = [string]$Messages[1].content })
    # Un contexto de mentira: no caben mas de $script:Lleno mensajes.
    if ($script:Lleno -gt 0 -and $Messages.Count -gt $script:Lleno) {
        return [pscustomobject]@{ Text = ''; Model = $null; Ok = $false; Error = 'HTTP 400: the request exceeds the available context size'; ToolCalls = @() }
    }
    $paso = ''
    if ($script:Guion.Count) { $paso = [string]$script:Guion[0]; $script:Guion = @($script:Guion | Select-Object -Skip 1) }
    $tcs = @()
    if ($paso) {
        $nombre, $arg = $paso -split ' ', 2
        if (-not $arg) { $arg = '{}' }
        $tcs = @([pscustomobject]@{ Id = "t$($script:Vistas.Count)"; Name = $nombre; Arguments = $arg })
    }
    return [pscustomobject]@{ Text = $(if ($paso) { '' } else { 'RESPUESTA' }); Model = 'falso'; Ok = $true; Error = $null; ToolCalls = $tcs
                              Finish = $script:Fin; Tokens = $script:Usados }
}
$script:Lleno = 0; $script:Fin = 'stop'; $script:Usados = 0; $script:Ctx = 0
function Get-AIContexto { param($Provider, [string]$Model) return $script:Ctx }

$prov = @{ Id = 'falso'; Label = 'falso'; BaseUrl = 'http://127.0.0.1:1/v1'; Model = 'falso'; NeedsKey = $false; Stream = $false; Extra = @{} }
$Model = 'falso'; $Temp = 0.7; $Plain = $true; $NoStream = $true; $rotulo = 'ia > '
$script:Web = $true; $script:Equipo = $true; $script:ComandosOn = $false
$script:SinHerramientas = @{}; $script:Comandos = @(); $script:Preferencias = @()
$DocDir = ''; $script:DocCarpetas = @(); $script:DocOlvidos = @()
$script:DocsOn = $false; $script:DocsNube = $false; $script:DocEstado = $null; $script:DocNubeDicho = $false
$messages = New-Object System.Collections.ArrayList
[void]$messages.Add(@{ role = 'system'; content = 'SIS' })

function Turno([string]$p, [string[]]$guion = @(), [string]$buscar = '') {
    $script:Guion = @($guion); $script:Vistas.Clear(); $script:Notas.Clear()
    $viejo = [Console]::Out; [Console]::SetOut([IO.TextWriter]::Null)
    try { $null = Invoke-AITurn $p 0 $buscar *>&1 } finally { [Console]::SetOut($viejo) }
    return , @($script:Vistas.ToArray())
}
function Iguales($v, [string]$herr, [string]$sis) { return (@($v | Where-Object { $_.Herr -ne $herr -or $_.Sis -ne $sis }).Count -eq 0) }

# ---- busqueda y datos del equipo ---------------------------------------------
Write-Output '--- busqueda y datos del equipo'
$v = Turno 'hola, que tal'
$H = $v[0].Herr; $S = $v[0].Sis
Ver 'se ofrecen las dos' ($H -eq 'buscar_web,datos_equipo') $H
Ver 'una pregunta cualquiera: sin aviso' ($v[0].Usuario -notmatch 'datos_equipo')

$v = Turno 'cuanta bateria me queda?'
Ver 'atajo del equipo: mismas herramientas y misma nota de sistema' (Iguales $v $H $S) "$($v[0].Herr)"
Ver 'atajo del equipo: los datos y el aviso van en la pregunta' ($v[0].Usuario -match 'DATOS-EQUIPO bateria' -and $v[0].Usuario -match '(?s)Nota del programa.*sin pedir datos_equipo') $v[0].Usuario
$v = Turno 'cuanta bateria me queda?' @('datos_equipo {"grupos":["red"]}')
Ver 'atajo del equipo: si la pide igual, se le lee una vez mas' ($v.Count -eq 2 -and $v[1].Rol -eq 'tool' -and $v[1].Ultimo -match 'DATOS-EQUIPO' -and (Iguales $v $H $S)) $v[1].Ultimo

$script:Lecturas = 0
$v = Turno 'cuanta bateria tiene el iphone 15?' @('datos_equipo {"grupos":["bateria"]}')
Ver 'otro aparato: mismas herramientas y misma nota de sistema' ($v.Count -eq 2 -and (Iguales $v $H $S)) "$($v[0].Herr)"
Ver 'otro aparato: el aviso va en la pregunta' ($v[0].Usuario -match '(?s)Nota del programa.*otro aparato')
Ver 'otro aparato: si pide datos_equipo, no se lee nada' ($script:Lecturas -eq 0 -and $v[1].Ultimo -match 'otro aparato' -and $v[1].Ultimo -notmatch 'DATOS-EQUIPO') $v[1].Ultimo
$v = Turno 'cuanta bateria tiene el iphone 15?' @('buscar_web {"consulta":"bateria iphone 15"}')
Ver 'otro aparato: buscar si se atiende' ($v.Count -eq 2 -and $v[1].Ultimo -match 'RESULTADOS de bateria iphone 15')

$script:Busquedas = 0
$b = 'buscar_web {"consulta":"x"}'
$v = Turno 'que paso hoy?' @($b, $b, $b)
Ver 'tres busquedas pedidas: se hacen dos' ($script:Busquedas -eq 2 -and $v.Count -eq 4 -and $v[3].Ultimo -match 'dos busquedas') $v[3].Ultimo
Ver 'y la lista no cambia por el camino' (Iguales $v $H $S) (($v | ForEach-Object { $_.Herr }) -join ' | ')

$v = Turno 'hola' @('inventada', 'inventada')
Ver 'dos peticiones no atendidas: la ultima vuelta va sin herramientas' ($v.Count -eq 3 -and $v[1].Herr -eq $H -and $v[2].Herr -eq '') (($v | ForEach-Object { $_.Herr }) -join ' | ')
Ver 'la memoria guarda pregunta y respuesta, no las vueltas' ($messages.Count -eq 15 -and $messages[14].content -eq 'RESPUESTA' -and @($messages | Where-Object { $_.role -eq 'tool' }).Count -eq 0) $messages.Count

$v = Turno 'y despues de todo eso?'
Ver 'tras todo eso, la charla sigue con la misma lista' (Iguales $v $H $S)
$v = Turno 'dolar hoy' @() 'tipo de cambio dolar'
Ver '/buscar: la misma lista' (Iguales $v $H $S) $v[0].Herr

# ---- comandos guardados --------------------------------------------------------
Write-Output '--- comandos guardados'
$script:ComandosOn = $true
$script:Comandos = @([pscustomobject]@{ Nombre = 'ip-publica'; Comando = 'x'; Descripcion = 'la IP publica' })
$v = Turno 'hola de nuevo'
$HC = $v[0].Herr; $SC = $v[0].Sis
Ver 'se ofrecen las tres' ($HC -eq 'buscar_web,datos_equipo,comando_guardado') $HC
$script:Busquedas = 0; $script:Corridas = 0
$v = Turno 'dime la ip publica' @('buscar_web {"consulta":"x"}')
Ver 'atajo del comando: se ejecuta y la lista no cambia' ($script:Corridas -eq 1 -and $v[0].Usuario -match 'SALIDA de ip-publica' -and (Iguales $v $HC $SC)) $v[0].Herr
Ver 'tras un comando no se atiende nada mas en el turno' ($script:Busquedas -eq 0 -and $v[1].Ultimo -match 'no se atienden mas herramientas') $v[1].Ultimo
$script:Corridas = 0; $script:Lecturas = 0
$v = Turno 'que tal va todo' @('comando_guardado {"nombre":"ip-publica"}', 'datos_equipo {"grupos":["red"]}')
Ver 'pedido por el modelo: se ejecuta, y lo siguiente no se atiende' ($script:Corridas -eq 1 -and $script:Lecturas -eq 0 -and $v.Count -eq 3 -and (Iguales $v $HC $SC)) (($v | ForEach-Object { $_.Herr }) -join ' | ')
$script:ComandosOn = $false; $script:Comandos = @()

# ---- documentos ------------------------------------------------------------------
Write-Output '--- documentos'
$tmp = Join-Path ([IO.Path]::GetTempPath()) ('turno-' + [Guid]::NewGuid().ToString('N').Substring(0, 6))
$neg = Join-Path $tmp 'negocio'; New-Item -ItemType Directory -Path $neg -Force | Out-Null
[IO.File]::WriteAllText((Join-Path $neg 'Horarios.txt'), "Horarios de la panaderia`r`n`r`nLa panaderia abre de lunes a sabado de 7:00 a 19:00. Los domingos abre de 8:00 a 13:00.`r`n", (New-Object Text.UTF8Encoding $false))
[IO.File]::WriteAllText((Join-Path $neg 'Precios.txt'), "Lista de precios`r`n`r`nEl pan frances cuesta 12 pesos y el cafe americano 25 pesos.`r`n", (New-Object Text.UTF8Encoding $false))
[IO.File]::WriteAllText((Join-Path $neg 'Personal.txt'), "Personal`r`n`r`nAna Torres es la encargada y Luis Rivas el panadero.`r`n", (New-Object Text.UTF8Encoding $false))
[IO.File]::WriteAllText((Join-Path $neg 'Proveedores.txt'), "Proveedores`r`n`r`nLa harina la trae Molinos del Norte cada martes.`r`n", (New-Object Text.UTF8Encoding $false))
$DocDir = Join-Path $tmp 'cache'
$script:DocCarpetas = @([pscustomobject]@{ Nombre = 'negocio'; Ruta = $neg; Tema = 'la panaderia: horarios'; Creado = '' })
$script:DocsOn = $true
$messages.Clear(); [void]$messages.Add(@{ role = 'system'; content = 'SIS' })

$v = Turno 'cual es la capital de Francia?'
$HD = $v[0].Herr; $SD = $v[0].Sis
Ver 'se ofrece consultar_documentos' ($HD -eq 'buscar_web,datos_equipo,consultar_documentos') $HD
Ver 'pregunta de otra cosa: no viajan fragmentos' ($v[0].Usuario -notmatch 'Horarios\.txt')
$v = Turno 'a que hora abre la panaderia los domingos?' @('consultar_documentos {"consulta":"horario domingo"}')
Ver 'pregunta de los documentos: viajan los fragmentos' ($v[0].Usuario -match 'Horarios\.txt' -and $v[0].Usuario -match '8:00 a 13:00') $v[0].Usuario
Ver 'y la lista y la nota de sistema son las mismas' ($v.Count -eq 2 -and (Iguales $v $HD $SD)) $v[0].Herr
Ver 'si ademas pide la herramienta, no se repite la consulta' ($v[1].Ultimo -match 'ya lo tienes delante' -and $v[1].Ultimo -notmatch 'Horarios\.txt') $v[1].Ultimo
$c = 'consultar_documentos {"consulta":"horario domingo"}'
$v = Turno 'y que mas me puedes contar?' @($c, $c)
Ver 'sin fragmentos en la pregunta: la primera consulta se atiende y la segunda no' ($v.Count -eq 3 -and $v[1].Ultimo -match 'Horarios\.txt' -and $v[2].Ultimo -match 'ya lo tienes delante' -and (Iguales $v $HD $SD)) $v[2].Ultimo
$v = Turno 'que hora es?'
Ver 'la hora: sin fragmentos y con la misma lista' ($v[0].Usuario -notmatch 'Horarios\.txt' -and (Iguales $v $HD $SD)) $v[0].Herr
$v = Turno 'dolar hoy' @() 'tipo de cambio dolar'
Ver '/buscar con documentos: la misma lista' (Iguales $v $HD $SD) $v[0].Herr

# ---- la charla que ya no cabe ---------------------------------------------------
Write-Output '--- la charla que ya no cabe'
$m = @(@{ role = 'system' }, @{ role = 'user' }, @{ role = 'assistant' }, @{ role = 'user' }, @{ role = 'assistant' }, @{ role = 'user' }, @{ role = 'assistant' }, @{ role = 'user' })
Ver 'corte: de tres turnos anteriores suelta dos' ((Get-AICorteCharla $m 0 7) -eq 4) (Get-AICorteCharla $m 0 7)
Ver 'corte: despues, el que queda' ((Get-AICorteCharla $m 4 7) -eq 6) (Get-AICorteCharla $m 4 7)
Ver 'corte: sin nada anterior que soltar, no cambia' ((Get-AICorteCharla $m 6 7) -eq 6)
Ver 'corte: al acabar el turno nunca suelta el ultimo' ((Get-AICorteCharla ($m + @{ role = 'assistant' }) 0 9) -eq 4 -and (Get-AICorteCharla $m[0..2] 0 3) -eq 0)

$script:DocsOn = $false; $script:Olvidados = 0
$messages.Clear(); [void]$messages.Add(@{ role = 'system'; content = 'SIS' })
foreach ($k in 1..4) { $null = Turno "pregunta $k" }
$script:Lleno = 6
$v = Turno 'pregunta 5'
Ver 'no cabe: suelta lo mas antiguo y repite la pregunta' ($v.Count -eq 2 -and $v[0].N -eq 10 -and $v[1].N -eq 6 -and $v[1].Primero -eq 'pregunta 3') "$($v.Count) peticiones, $($v[1].N) mensajes, empieza en «$($v[1].Primero)»"
Ver 'no cabe: lo dice' (@($script:Notas | Where-Object { $_ -match 'ya no cabe' }).Count -eq 1) ($script:Notas -join ' | ')
Ver 'no cabe: la memoria sigue entera (para /save) y la respuesta queda guardada' ($messages.Count -eq 11 -and $messages[1].content -eq 'pregunta 1' -and $messages[10].content -eq 'RESPUESTA' -and $script:Olvidados -eq 4) "$($messages.Count), olvidados $($script:Olvidados)"
$v = Turno 'pregunta 6'
Ver 'no cabe: la siguiente vuelve a soltar, sin perder la pregunta' ($v.Count -eq 2 -and $v[1].Primero -eq 'pregunta 5' -and $v[1].Usuario -match '^pregunta 6') "$($v.Count) peticiones, empieza en «$($v[1].Primero)»"
$script:Lleno = 1; $antes = $messages.Count
$v = Turno 'pregunta 7'
Ver 'no cabe ni sola: falla sin dar vueltas y la pregunta no queda en la memoria' ($v.Count -le 3 -and $messages.Count -eq $antes) "$($v.Count) peticiones, $($messages.Count) mensajes"
$script:Lleno = 0

$script:Olvidados = 0
$messages.Clear(); [void]$messages.Add(@{ role = 'system'; content = 'SIS' })
foreach ($k in 1..3) { $null = Turno "pregunta $k" }
$script:Fin = 'length'
$null = Turno 'pregunta 4'
Ver 'respuesta cortada: lo dice' (@($script:Notas | Where-Object { $_ -match 'se cort' }).Count -eq 1) ($script:Notas -join ' | ')
Ver 'respuesta cortada, sin saber el contexto: no suelta nada' ($script:Olvidados -eq 0)
$script:Fin = 'stop'; $script:Ctx = 4096; $script:Usados = 1000
$null = Turno 'pregunta 5'
Ver 'contexto por debajo del 55 %: no suelta nada' ($script:Olvidados -eq 0 -and @($script:Notas | Where-Object { $_ -match 'llenando' }).Count -eq 0)
$script:Usados = 3000
$null = Turno 'pregunta 6'
Ver 'contexto por encima del 55 %: suelta la mitad mas antigua y lo dice' ($script:Olvidados -eq 6 -and @($script:Notas | Where-Object { $_ -match 'llenando' }).Count -eq 1) "olvidados $($script:Olvidados)"
$v = Turno 'pregunta 7'
Ver 'y la pregunta siguiente ya viaja sin ella' ($v.Count -eq 1 -and $v[0].Primero -eq 'pregunta 4' -and $v[0].N -eq 8) "empieza en «$($v[0].Primero)», $($v[0].N) mensajes"
$script:Usados = 0; $script:Ctx = 0; $script:Olvidados = 0

# Un modelo al que no se le ofrecen herramientas: ni lista ni avisos de ellas.
$prov.Tools = $false
$messages.Clear(); [void]$messages.Add(@{ role = 'system'; content = 'SIS' })
$v = Turno 'cuanta bateria me queda?'
Ver 'modelo sin herramientas: no se ofrece ninguna ni se nombran en el aviso' ($v[0].Herr -eq '' -and $v[0].Usuario -match 'DATOS-EQUIPO' -and $v[0].Usuario -notmatch 'sin pedir datos_equipo') $v[0].Usuario

Remove-Item -LiteralPath $tmp -Recurse -Force -ErrorAction SilentlyContinue
Write-Output "MAL = $mal de $n"
exit $mal
