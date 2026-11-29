# Datos del equipo (lib\equipo.ps1): reloj, grupos pedidos, formato con un
# equipo de mentira, la herramienta, el propio fichero y, al final, la lectura
# de verdad de este equipo (se ensena en pantalla y no se guarda en ningun sitio).
param([string]$Raiz = (Split-Path -Parent $PSScriptRoot))
$ErrorActionPreference = 'Stop'
. (Join-Path $Raiz 'lib\equipo.ps1')
$mal = 0
function Plano([string]$x) { return ($x.Normalize([Text.NormalizationForm]::FormD) -replace '\p{Mn}', '') }
function Ver([string]$que, [bool]$ok, $extra = '') { if ($ok) { Write-Host "  ok   $que" } else { $script:mal++; Write-Host "  MAL  $que  $extra" } }

# reloj
$t = Get-AIClockText ([DateTime]'2026-11-14T10:07:00')
Ver 'reloj por la manana' ((Plano $t) -match '^sabado 14 de noviembre de 2026, 10:07 a\. m\. \(zona UTC[+-]\d\d:\d\d\)$') $t
$t = Get-AIClockText ([DateTime]'2026-03-04T00:05:00')
Ver 'medianoche es 12 a. m.' ((Plano $t) -like 'miercoles 4 de marzo de 2026, 12:05 a. m. (zona*') $t
$t = Get-AIClockText ([DateTime]'2026-03-04T13:05:00')
Ver 'la una de la tarde' ((Plano $t) -like '*, 1:05 p. m. (zona*') $t
$t = Get-AIClockText ([DateTime]'2026-03-04T12:00:00')
Ver 'mediodia es 12 p. m.' ((Plano $t) -like '*, 12:00 p. m. (zona*') $t
$n = Get-AIClockNote ([DateTime]'2026-11-14T10:07:00')
Ver 'la nota conserva la fecha ISO' ($n.StartsWith('Hoy es 2026-11-14.')) $n
Ver 'la nota da hora y fecha' ((Plano $n) -like '*la hora es 10:07 a. m. y la fecha es sabado 14 de noviembre de 2026.*') $n

# grupos pedidos
function G($s) { (ConvertTo-AIEquipoGroups $s) -join ',' }
Ver 'json con lista'            ((G '{"datos":["red"]}') -eq 'red')
Ver 'json con dos, en orden'    ((G '{"datos":["disco","bateria"]}') -eq 'bateria,disco')
Ver 'json con cadena y comas'   ((G '{"datos":"memoria, procesador"}') -eq 'procesador,memoria')
Ver 'acentos y alias'           ((G ('{"datos":["Bater' + [char]0xED + 'a","IP","RAM","gr' + [char]0xE1 + 'fica"]}')) -eq 'bateria,red,memoria,grafica')
# el comando /equipo del modo interactivo
function Cmd($linea) {
    if ($linea -match '^/equipo\s+(on|off|si|no)$') { return 'interruptor:' + $Matches[1] }
    if ($linea -match '^/equipo(\s+(.+))?$') { return (ConvertTo-AIEquipoGroups ([string]$Matches[2])) -join ',' }
    return 'al modelo'
}
Ver '/equipo: todos'        ((Cmd '/equipo') -eq ($AI_EQUIPO_GRUPOS -join ','))
Ver '/equipo red'           ((Cmd '/equipo red') -eq 'red')
Ver '/equipo wifi y disco'  ((Cmd '/equipo wifi y disco') -eq 'red,disco')
Ver '/equipo off'           ((Cmd '/equipo off') -eq 'interruptor:off')
Ver '/equipos no es comando' ((Cmd '/equipos') -eq 'al modelo')
Ver 'lo que no esta se ignora'  ((G '{"datos":["red","borrar-todo","calc.exe"]}') -eq 'red')
Ver 'nada valido: todos'        ((G '{"datos":["formatear"]}') -eq ($AI_EQUIPO_GRUPOS -join ','))
Ver 'vacio: todos'              ((G '') -eq ($AI_EQUIPO_GRUPOS -join ','))
Ver 'json roto: todos'          ((G '{"datos":[') -eq ($AI_EQUIPO_GRUPOS -join ','))
Ver 'otra clave'                ((G '{"grupo":"wifi"}') -eq 'red')
Ver 'texto del usuario'         ((G 'red disco') -eq 'red,disco')

# duraciones y numeros
Ver '45 min'      ((Plano (Format-AIDuration 45)) -eq '45 min')
Ver '2 h 10 min'  ((Plano (Format-AIDuration 130)) -eq '2 h 10 min')
Ver '3 h'         ((Plano (Format-AIDuration 180)) -eq '3 h')
Ver '2 dias 2 h'  ((Plano (Format-AIDuration 3000)) -eq '2 dias 2 h')
Ver '1 dia'       ((Plano (Format-AIDuration 1440)) -eq '1 dia')
Ver 'coma decimal' ((Format-AINumber 15.82) -eq '15,8')
Ver 'entero sin coma' ((Format-AINumber 16) -eq '16')

# formato con un equipo de mentira
$lin = Format-AIEquipo 'bateria' @{ hay = $true; porcentaje = 73; enchufado = $false; cargando = $false; minutos = 130 }
Ver 'bateria sin enchufar' ((Plano $lin[0]) -eq '- Bateria: 73 %, sin enchufar a la corriente. Windows calcula que quedan unas 2 h 10 min.') $lin[0]
$lin = Format-AIEquipo 'bateria' @{ hay = $true; porcentaje = 100; enchufado = $true; cargando = $false; minutos = $null }
Ver 'bateria enchufada' ((Plano $lin[0]) -eq '- Bateria: 100 %, enchufado a la corriente.') $lin[0]
$lin = Format-AIEquipo 'bateria' @{ hay = $false }
Ver 'sin bateria' ((Plano $lin[0]) -like '*no tiene bateria*') $lin[0]
$lin = Format-AIEquipo 'red' @{ internet = $false; wifi = @{ ssid = 'Red de pruebas'; senal = 82 }
    conexiones = @(@{ nombre = 'Wi-Fi'; tipo = 'wifi'; ip = '192.168.50.23'; puerta = '192.168.50.1'; dns = @('192.168.50.1', '9.9.9.9'); mbps = 300 }) }
Ver 'red: cuatro lineas' ($lin.Count -eq 4) $lin.Count
Ver 'red: sin internet' ((Plano $lin[0]) -like '- Internet: no,*') $lin[0]
Ver 'red: wifi' ((Plano $lin[1]) -eq '- Red wifi a la que esta conectado: "Red de pruebas", con senal del 82 %.') $lin[1]
Ver 'red: ip' ((Plano $lin[2]) -eq '- Direccion IP de este equipo en la red local: 192.168.50.23 (por wifi, adaptador "Wi-Fi"); puerta de enlace (router): 192.168.50.1; servidores DNS: 192.168.50.1 y 9.9.9.9; velocidad del enlace: 300 Mbps.') $lin[2]
Ver 'red: la publica no se inventa' ((Plano $lin[3]) -like '*IP publica*no esta en el equipo*') $lin[3]
$lin = Format-AIEquipo 'red' @{ internet = $null; wifi = $null; conexiones = @() }
Ver 'red: sin conexiones' ((Plano $lin[0]) -like '*ninguna activa*') $lin[0]
$lin = Format-AIEquipo 'disco' @{ unidades = @(@{ unidad = 'C:'; etiqueta = 'Windows'; totalGB = 476.3; libreGB = 120.4; tipo = 'fijo' }) }
Ver 'disco' ((Plano $lin[0]) -eq '- Disco C: (fijo, "Windows"): 476,3 GB en total; 120,4 GB libres y 355,9 GB ocupados.') $lin[0]
$lin = Format-AIEquipo 'memoria' @{ totalMB = 16200; libreMB = 6350 }
Ver 'memoria' ((Plano $lin[0]) -eq '- Memoria RAM: 15,8 GB en total; ahora hay 6,2 GB libres y 9,6 GB en uso.') $lin[0]
$lin = Format-AIEquipo 'grafica' @{ nombres = @('A', 'B') }
Ver 'dos graficas' ((Plano $lin[0]) -eq '- Tarjetas graficas (2): A; B.') $lin[0]

# la herramienta viaja bien como JSON
$j = @{ tools = @($AI_EQUIPO_TOOL) } | ConvertTo-Json -Depth 10 -Compress
$o = $j | ConvertFrom-Json
Ver 'herramienta: nombre' ($o.tools[0].function.name -eq 'datos_equipo')
Ver 'herramienta: enum de ocho' (@($o.tools[0].function.parameters.properties.datos.items.enum).Count -eq 8)
Ver 'herramienta: required es lista' ($j -match '"required":\["datos"\]') $j

# solo ASCII en el fichero (aparte del BOM)
$bytes = [IO.File]::ReadAllBytes((Join-Path $Raiz 'lib\equipo.ps1'))
$txt = [Text.Encoding]::GetEncoding(28591).GetString($bytes)
Ver 'equipo.ps1 lleva BOM' ($bytes[0] -eq 0xEF -and $bytes[1] -eq 0xBB -and $bytes[2] -eq 0xBF)
Ver 'sin mayusculas acentuadas (romperian el analisis sin BOM)' (-not [regex]::IsMatch($txt, [string][char]0xC3 + '[' + [char]0x80 + '-' + [char]0x9F + ']'))
# ninguna orden externa salvo netsh con argumentos fijos, y ninguna peticion a internet
$src = [IO.File]::ReadAllText((Join-Path $Raiz 'lib\equipo.ps1'))
Ver 'sin Invoke-Expression ni Start-Process ni cmd' ($src -notmatch 'Invoke-Expression|\biex\b|Start-Process|cmd\.exe|powershell\.exe')
Ver 'sin peticiones web' ($src -notmatch 'WebRequest|WebClient|Invoke-RestMethod|TcpClient|https?://')
Ver 'netsh con argumentos fijos' (([regex]::Matches($src, '&\s*\$netsh[^\r\n]*')).Count -eq 1 -and $src -match '& \$netsh wlan show interfaces 2>\$null')

# el reloj en la peticion (Get-AITurnMessages de bin\ai.ps1): al final del
# mensaje del usuario de este turno, nunca en la instruccion de sistema, que
# asi no cambia de un minuto a otro y el servidor no tiene que releerla.
. (Join-Path $Raiz 'lib\preferencias.ps1')
$ast = [System.Management.Automation.Language.Parser]::ParseFile((Join-Path $Raiz 'bin\ai.ps1'), [ref]$null, [ref]$null)
$d = $ast.Find({ param($x) $x -is [System.Management.Automation.Language.FunctionDefinitionAst] -and $x.Name -eq 'Get-AITurnMessages' }, $true)
. ([scriptblock]::Create($d.Extent.Text))
$script:Web = $false; $script:Preferencias = @()
$messages = New-Object System.Collections.ArrayList
[void]$messages.Add(@{ role = 'system'; content = 'SIS' })
[void]$messages.Add(@{ role = 'user'; content = 'hola' })
$t1 = Get-AITurnMessages $false $false $true '' 1 $false $false
$sys1 = [string]$t1[0].content
Ver 'reloj: fuera de la instruccion de sistema' ($sys1 -notmatch 'Hoy es \d{4}-' -and $sys1 -notmatch 'respuestas anteriores') $sys1
Ver 'reloj: al final del mensaje del usuario' ([string]$t1[1].content -match '^hola\n\nNota del programa, no del usuario: Hoy es \d{4}-\d\d-\d\d\.') $t1[1].content
Ver 'reloj: en el primer turno, sin aviso de horas anteriores' ([string]$t1[1].content -notmatch 'respuestas anteriores')
Ver 'reloj: la memoria queda como se escribio' ($messages[1].content -eq 'hola') $messages[1].content
$t2 = Get-AITurnMessages $false $false $false 'ANEXO' 1 $false $false
Ver 'reloj: detras del anexo' ([string]$t2[1].content -match '^hola\n\nANEXO\n\nNota del programa') $t2[1].content
[void]$messages.Add(@{ role = 'assistant'; content = 'Hola.' })
[void]$messages.Add(@{ role = 'user'; content = 'que hora es' })
$t3 = Get-AITurnMessages $false $false $true '' 3 $false $false
Ver 'reloj: la instruccion de sistema es la misma en el segundo turno' ([string]$t3[0].content -eq $sys1) $t3[0].content
Ver 'reloj: el turno anterior viaja sin nota' ([string]$t3[1].content -eq 'hola') $t3[1].content
Ver 'reloj: el turno nuevo lleva la hora y el aviso' ([string]$t3[3].content -match '(?s)^que hora es\n\nNota del programa.*respuestas anteriores') $t3[3].content
[void]$messages.Add(@{ role = 'assistant'; content = ''; tool_calls = @() })
[void]$messages.Add(@{ role = 'tool'; tool_call_id = 'x'; content = 'dato' })
$t4 = Get-AITurnMessages $false $false $true '' -1 $false $false
Ver 'reloj: sin indice, en el ultimo mensaje del usuario' ([string]$t4[3].content -match '^que hora es\n\nNota del programa' -and [string]$t4[5].content -eq 'dato')

# la lectura de verdad
$sw = [Diagnostics.Stopwatch]::StartNew()
$e = Get-AIEquipoText $AI_EQUIPO_GRUPOS -Reloj
$ms1 = $sw.ElapsedMilliseconds
$sw.Restart(); $null = Get-AIEquipoText @('red') -ParaModelo; $ms2 = $sw.ElapsedMilliseconds
Ver 'las ocho lecturas dan dato' ($e.Fallidos.Count -eq 0) ($e.Fallidos -join ',')
Write-Host ''
Write-Host $e.Text
Write-Host ''
Write-Host "todo: $ms1 ms; solo red, segunda vez: $ms2 ms"
Write-Host "MAL = $mal"
exit $mal
