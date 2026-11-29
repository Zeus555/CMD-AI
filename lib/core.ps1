#requires -Version 5.1
# ============================================================================
#  core.ps1 - Nucleo unico agnostico del proveedor.
#  Cero curl, cero gawk, cero regex sobre JSON, cero desplazamientos de bytes.
#
#  NOTA sobre Set-StrictMode: NO se activa a proposito. En SSE los eventos
#  llegan con formas irregulares (choices vacio, delta sin content) y sin
#  StrictMode esos accesos devuelven $null en silencio, que es justo lo que
#  queremos. Con StrictMode 2.0 lanzarian PropertyNotFoundException.
# ============================================================================

. (Join-Path $PSScriptRoot 'idioma.ps1')

function Get-AIKey {
    <#  Lee la clave. Nunca viaja por una linea de comandos.  #>
    param([hashtable]$Provider)

    $n = $Provider.KeyVar

    # Leer el ambito 'User' va directo a HKCU\Environment, asi que la clave se
    # ve en el mismo instante en que se guarda: sin abrir consola nueva, sin
    # cerrar sesion, sin reiniciar.
    $k = [Environment]::GetEnvironmentVariable($n, 'User')
    if ([string]::IsNullOrWhiteSpace($k)) {
        $k = [Environment]::GetEnvironmentVariable($n, 'Process')
    }
    if ([string]::IsNullOrWhiteSpace($k)) {
        if (-not $Provider.NeedsKey) { return 'ollama' }   # el shim lo ignora
        return $null
    }
    return $k.Trim()
}

# ---------------------------------------------------------------------------
#  Filtro de <think>
#  Los modelos de razonamiento locales devuelven <think>...</think> dentro de
#  content. Mirar cada fragmento SSE por separado NO funciona: llegan de 1 a 4
#  caracteres y la etiqueta viene partida ('<thi' + 'nk>razonando'). Hay que
#  acumular. Ademas se retiene una cola del tamano de la etiqueta mas larga
#  para no soltar medio '</think>' al usuario.
# ---------------------------------------------------------------------------
function New-AIThinkFilter {
    return [pscustomobject]@{ Buf = ''; Dentro = $false }
}

function Invoke-AIThinkFilter {
    <#  Recibe un fragmento y devuelve SOLO el texto que debe verse.  #>
    param([pscustomobject]$F, [string]$Token)

    $F.Buf += $Token
    $salida = ''

    while ($true) {
        if (-not $F.Dentro) {
            $i = $F.Buf.IndexOf('<think>')
            if ($i -ge 0) {
                $salida += $F.Buf.Substring(0, $i)
                $F.Buf = $F.Buf.Substring($i + 7)
                $F.Dentro = $true
                continue
            }
            # Retener una cola por si '<think>' viene partido entre fragmentos.
            $keep = [Math]::Min(7, $F.Buf.Length)
            if ($F.Buf.Length -gt $keep) {
                $salida += $F.Buf.Substring(0, $F.Buf.Length - $keep)
                $F.Buf = $F.Buf.Substring($F.Buf.Length - $keep)
            }
            break
        }
        else {
            $i = $F.Buf.IndexOf('</think>')
            if ($i -ge 0) {
                $F.Buf = $F.Buf.Substring($i + 8)
                $F.Dentro = $false
                continue
            }
            # Dentro del bloque no sale nada; se retiene solo la cola.
            $keep = [Math]::Min(8, $F.Buf.Length)
            if ($F.Buf.Length -gt $keep) { $F.Buf = $F.Buf.Substring($F.Buf.Length - $keep) }
            break
        }
    }
    return $salida
}

function Close-AIThinkFilter {
    <#  Suelta lo que quede pendiente al terminar el flujo.  #>
    param([pscustomobject]$F)
    if ($F.Dentro) { $F.Buf = ''; return '' }
    $r = $F.Buf; $F.Buf = ''
    return $r
}

function Get-AIErrorText {
    <#  Traduce un fallo HTTP a una linea legible.
        Las APIs NO comparten forma de error:
          OpenAI / Ollama -> {"error":{"message":"..."}}   (objeto)
          xAI             -> {"code":"...","error":"..."}  (cadena plana)
          xAI con JSON malformado -> texto plano, ni siquiera JSON
        Ademas xAI responde 400 (no 401) a una clave invalida, asi que NO se
        ramifica por codigo de estado: se muestran codigo y mensaje siempre. #>
    param($ErrorRecord)

    $resp = $null
    try { $resp = $ErrorRecord.Exception.Response } catch { }
    if (-not $resp) {
        return (L "sin respuesta del servidor -> $($ErrorRecord.Exception.Message)" "no response from the server -> $($ErrorRecord.Exception.Message)")
    }

    $code = 0
    try { $code = [int]$resp.StatusCode } catch { }

    $raw = ''
    try {
        # Con HttpWebRequest crudo el stream de error NO viene consumido
        # (a diferencia de Invoke-RestMethod), asi que aqui si se puede leer.
        $s = $resp.GetResponseStream()
        if ($s) {
            $rd = New-Object System.IO.StreamReader($s, [Text.Encoding]::UTF8)
            $raw = $rd.ReadToEnd()
            $rd.Close()
        }
    } catch { }

    $msg = $null
    if (-not [string]::IsNullOrWhiteSpace($raw)) {
        try {
            $o = $raw | ConvertFrom-Json
            if     ($o.error -is [string]) { $msg = $o.error }          # xAI
            elseif ($o.error)              { $msg = $o.error.message }  # OpenAI/Ollama
            elseif ($o.message)            { $msg = $o.message }
        } catch {
            $msg = $raw.Trim()                                          # texto plano
        }
    }
    if ([string]::IsNullOrWhiteSpace($msg)) { $msg = (L '(sin cuerpo)' '(no body)') }

    return ("HTTP {0} -> {1}" -f $code, ($msg -replace '\s+', ' ').Trim())
}

function Invoke-AIChat {
    <#  Una sola funcion para todos los proveedores.
        Devuelve [pscustomobject] @{ Text; Model; Ok; Error }
        Si se pasa -OnToken, se invoca por cada fragmento ya filtrado.  #>
    param(
        [Parameter(Mandatory)][hashtable]$Provider,
        [Parameter(Mandatory)][array]$Messages,
        [string]$Model,
        [double]$Temperature = 0.7,
        [scriptblock]$OnToken,
        [switch]$NoStream,
        [int]$TimeoutSec = 30,
        # Herramientas que se ofrecen al modelo (ver web.ps1). Si el modelo
        # pide una, la respuesta trae ToolCalls y normalmente Text vacio.
        [array]$Tools
    )

    $key = Get-AIKey $Provider
    if (-not $key) {
        return [pscustomobject]@{
            Text = ''; Model = $null; Ok = $false
            Error = (L "falta la variable de entorno $($Provider.KeyVar). Ejecuta:  AI -SetKey $($Provider.KeyVar)" "the environment variable $($Provider.KeyVar) is missing. Run:  AI -SetKey $($Provider.KeyVar)")
        }
    }

    if (-not $Model) { $Model = $Provider.Model }
    # Plazo propio del proveedor (campo Timeout de providers.ps1). Un
    # -TimeoutSec explicito siempre gana.
    if ($Provider.Timeout -and -not $PSBoundParameters.ContainsKey('TimeoutSec')) {
        $TimeoutSec = [int]$Provider.Timeout
    }
    $stream = (-not $NoStream) -and $Provider.Stream

    # ---- Cuerpo de la peticion -------------------------------------------
    $body = @{
        model       = $Model
        messages    = @($Messages)
        temperature = $Temperature
        stream      = $stream
    }
    foreach ($k in $Provider.Extra.Keys) { $body[$k] = $Provider.Extra[$k] }
    if ($Tools -and $Tools.Count) { $body.tools = @($Tools) }

    # -Depth 10 es OBLIGATORIO: con la profundidad por defecto (2)
    # ConvertTo-Json escribe la cadena literal "System.Collections.Hashtable"
    # sin dar ningun error ni aviso.
    $json  = $body | ConvertTo-Json -Depth 10 -Compress
    $bytes = [Text.Encoding]::UTF8.GetBytes($json)

    # ---- Peticion ---------------------------------------------------------
    $url = $Provider.BaseUrl.TrimEnd('/') + '/chat/completions'
    $req = [System.Net.HttpWebRequest]::Create($url)
    $req.Method           = 'POST'
    $req.ContentType      = 'application/json; charset=utf-8'
    $req.ContentLength    = $bytes.Length
    $req.Timeout          = $TimeoutSec * 1000   # conectar + enviar + esperar el inicio de la respuesta
    $req.ReadWriteTimeout = 600000               # leer: el modelo puede tardar
    $req.UserAgent        = 'PRC-AI/2.0'
    $req.ServicePoint.Expect100Continue = $false
    # La clave vive en una cabecera en memoria. Nunca en el PEB de un proceso,
    # asi que no aparece en Win32_Process.CommandLine como pasaba con curl.
    $req.Headers.Add('Authorization', "Bearer $key")
    # El proxy del sistema rompe localhost: para los servidores locales
    # (Ollama, llama-server) se desactiva.
    if ($url -match '^http://(localhost|127\.0\.0\.1)') { $req.Proxy = $null }

    $resp = $null
    try {
        $rs = $req.GetRequestStream()
        $rs.Write($bytes, 0, $bytes.Length)
        $rs.Close()
        $resp = $req.GetResponse()
    }
    catch [System.Net.WebException] {
        # ESTO es lo que `for /F ... in ('curl ...')` jamas pudo detectar.
        $err = Get-AIErrorText $_
        # ConnectFailure = nadie escucha en esa direccion. En un servidor local
        # el arreglo es arrancarlo y el proveedor sabe como (campo Hint de
        # providers.ps1). Un plazo vencido NO entra aqui: es otro Status.
        if ($Provider.Hint -and $_.Exception.Status -eq [System.Net.WebExceptionStatus]::ConnectFailure) {
            $err = (L "nadie escucha en $($Provider.BaseUrl). " "nothing is listening at $($Provider.BaseUrl). ") + (Get-AIProviderHint $Provider)
        }
        return [pscustomobject]@{
            Text = ''; Model = $null; Ok = $false; Error = $err; ToolCalls = @()
        }
    }
    catch {
        return [pscustomobject]@{
            Text = ''; Model = $null; Ok = $false; Error = $_.Exception.Message; ToolCalls = @()
        }
    }

    # ---- Lectura ----------------------------------------------------------
    $sb        = New-Object System.Text.StringBuilder
    $realModel = $null
    # Un flujo SSE bien terminado trae finish_reason y/o 'data: [DONE]'. Si el
    # servidor cierra la conexion antes (un llama-server en modo router que
    # descarga el modelo porque otro cliente pidio el otro), el flujo acaba
    # limpio y a medias: sin esta marca se daba por buena una respuesta cortada.
    $completo  = $false
    # Por que termino (finish_reason: 'length' es una respuesta cortada por
    # falta de sitio) y cuantos tokens lleva la charla con esta respuesta, si
    # el servidor lo dice: llama-server en "timings", otros en "usage".
    $fin       = ''
    $usados    = 0
    $filtro    = if ($Provider.HideThink) { New-AIThinkFilter } else { $null }
    # Peticiones de herramienta. En streaming llegan a trozos: el primer
    # fragmento trae id y nombre, los siguientes solo pedazos de "arguments"
    # ('{', '"consulta', '":', ...). Se juntan por su "index".
    $llamadas  = [ordered]@{}

    # StreamReader con UTF8 mantiene el estado del decodificador entre
    # lecturas, asi que un caracter multibyte partido entre dos paquetes TCP
    # se recompone bien. Por eso NO se leen bytes a mano.
    $sr = New-Object System.IO.StreamReader($resp.GetResponseStream(), [Text.Encoding]::UTF8)
    try {
        if ($stream) {
            while (-not $sr.EndOfStream) {
                $line = $sr.ReadLine()
                if ([string]::IsNullOrWhiteSpace($line))  { continue }
                if (-not $line.StartsWith('data:'))       { continue }
                $d = $line.Substring(5).Trim()
                if ($d -eq '[DONE]') { $completo = $true; break }

                $ev = $null
                try { $ev = $d | ConvertFrom-Json } catch { continue }

                # El modelo REAL se lee de la respuesta, nunca se da por hecho
                # el que se pidio: xAI sustituye nombres retirados en silencio.
                if (-not $realModel -and $ev.model) { $realModel = $ev.model }
                # Un evento de error en mitad del flujo no trae choices:
                # indexar $null lanzaria 'Cannot index into a null array'.
                $ch = @($ev.choices)[0]
                if ($ch.finish_reason) { $completo = $true; $fin = [string]$ch.finish_reason }
                if ($ev.timings) { $usados = [int]$ev.timings.cache_n + [int]$ev.timings.prompt_n + [int]$ev.timings.predicted_n }
                elseif ($ev.usage.total_tokens) { $usados = [int]$ev.usage.total_tokens }

                foreach ($tc in @($ch.delta.tool_calls)) {
                    if (-not $tc) { continue }
                    $ix = [string]$(if ($null -ne $tc.index) { $tc.index } else { $llamadas.Count })
                    if (-not $llamadas.Contains($ix)) {
                        $llamadas[$ix] = @{ Id = ''; Name = ''; Args = (New-Object System.Text.StringBuilder) }
                    }
                    if ($tc.id)                 { $llamadas[$ix].Id   = $tc.id }
                    if ($tc.function.name)      { $llamadas[$ix].Name = $tc.function.name }
                    if ($tc.function.arguments) { [void]$llamadas[$ix].Args.Append($tc.function.arguments) }
                }

                $tok = $ch.delta.content
                if ($tok) {
                    if ($filtro) { $tok = Invoke-AIThinkFilter $filtro $tok }
                    if ($tok) {
                        [void]$sb.Append($tok)
                        if ($OnToken) { & $OnToken $tok }
                    }
                }
            }
            if ($filtro) {
                $tok = Close-AIThinkFilter $filtro
                if ($tok) {
                    [void]$sb.Append($tok)
                    if ($OnToken) { & $OnToken $tok }
                }
            }
        }
        else {
            $all = $sr.ReadToEnd()
            $o   = $all | ConvertFrom-Json      # inmune a saltos de linea y sangrado
            $realModel = $o.model
            $fin = [string]$o.choices[0].finish_reason
            if ($o.timings) { $usados = [int]$o.timings.cache_n + [int]$o.timings.prompt_n + [int]$o.timings.predicted_n }
            elseif ($o.usage.total_tokens) { $usados = [int]$o.usage.total_tokens }
            $i = 0
            foreach ($tc in @($o.choices[0].message.tool_calls)) {
                if (-not $tc) { continue }
                $a = New-Object System.Text.StringBuilder
                [void]$a.Append([string]$tc.function.arguments)
                $llamadas[[string]$i] = @{ Id = $tc.id; Name = $tc.function.name; Args = $a }
                $i++
            }
            $tok = $o.choices[0].message.content
            if ($tok) {
                if ($filtro) {
                    $tok = (Invoke-AIThinkFilter $filtro $tok) + (Close-AIThinkFilter $filtro)
                }
                if ($tok) {
                    [void]$sb.Append($tok)
                    if ($OnToken) { & $OnToken $tok }
                }
            }
        }
    }
    finally {
        $sr.Close()
        if ($resp) { $resp.Close() }
    }

    if ($stream -and -not $completo) {
        $corte = (L 'la respuesta se corto: el servidor cerro el flujo sin terminarla.' 'the answer was cut off: the server closed the stream before finishing it.')
        if ($Provider.Hint) {
            $corte += (L ' Pasa si otro cliente pide el otro modelo (solo cabe uno en memoria): repite la pregunta.' ' This happens when another client asks for the other model (only one fits in memory): ask again.')
        }
        return [pscustomobject]@{
            Text = $sb.ToString(); Model = $realModel; Ok = $false; Error = $corte; ToolCalls = @()
        }
    }

    $tools = @()
    $n = 0
    foreach ($k in $llamadas.Keys) {
        $l = $llamadas[$k]
        if (-not $l.Name) { continue }
        $n++
        # Algunos servidores no ponen id: se inventa uno, que solo sirve para
        # emparejar la respuesta de la herramienta con su peticion.
        $id = if ($l.Id) { $l.Id } else { 'llamada_' + $n }
        $tools += [pscustomobject]@{ Id = $id; Name = $l.Name; Arguments = $l.Args.ToString() }
    }

    return [pscustomobject]@{
        Text      = $sb.ToString()
        Model     = $realModel
        Ok        = $true
        Error     = $null
        ToolCalls = $tools
        Finish    = $fin
        Tokens    = $usados
    }
}

function Get-AICorteCharla {
    <#  Cuantos mensajes del principio de la charla (sin contar la instruccion
        de sistema) dejar de mandar cuando ya no cabe en el contexto. Suelta
        mas o menos la mitad de los turnos que aun viajan, y siempre corta
        delante de un mensaje del usuario, para que la charla que queda
        empiece por una pregunta. $Turno es la posicion del mensaje del
        usuario de este turno: como mucho se suelta todo lo anterior a el.
        Devuelve el mismo $Olvidados si no queda nada que soltar.
        Se suelta la mitad de golpe y no un turno cada vez porque cada corte
        cambia el principio de la peticion y obliga al servidor a releer lo
        que queda: mejor una vez cada muchos turnos que en cada pregunta.  #>
    param([array]$Mensajes, [int]$Olvidados, [int]$Turno)
    $cand = @(for ($k = $Olvidados + 2; $k -le $Turno -and $k -lt $Mensajes.Count; $k++) { if ($Mensajes[$k].role -eq 'user') { $k } })
    if (-not $cand.Count) { return $Olvidados }
    return $cand[[int][Math]::Floor(($cand.Count - 1) / 2)] - 1
}

function Test-AIProvider {
    <#  Diagnostico barato: dice si hay clave, si el extremo contesta y, en los
        proveedores locales, si ofrece el modelo de la entrada.  #>
    param([hashtable]$Provider)

    $key = Get-AIKey $Provider
    # Get-AIKey devuelve un relleno para los proveedores que no piden clave.
    # Mostrarlo como "definida (6 chars)" haria creer que hay una guardada.
    $real = [Environment]::GetEnvironmentVariable($Provider.KeyVar, 'User')
    $r = [ordered]@{
        Proveedor = $Provider.Label
        Variable  = $Provider.KeyVar
        Clave     = if ($real)                   { (L 'definida (' 'set (') + $real.Length + ' chars)' }
                    elseif (-not $Provider.NeedsKey) { (L 'no hace falta' 'not needed') }
                    else                         { (L 'FALTA' 'MISSING') }
        Modelo    = $Provider.Model
        Estado    = (L 'no probado' 'not tested')
    }
    if (-not $key) { $r.Estado = (L 'sin clave' 'no key'); return [pscustomobject]$r }

    # /v1/models responde en todos y no gasta tokens.
    $url = $Provider.BaseUrl.TrimEnd('/') + '/models'
    try {
        $req = [System.Net.HttpWebRequest]::Create($url)
        $req.Timeout = 10000
        $req.Headers.Add('Authorization', "Bearer $key")
        if ($url -match '^http://(localhost|127\.0\.0\.1)') { $req.Proxy = $null }
        $resp = $req.GetResponse()
        $r.Estado = 'OK'
        # Solo en los locales: que el servidor conteste no dice que ofrezca el
        # modelo de ESTA entrada (dos entradas pueden compartir servidor, y en
        # ese puerto puede haber un llama-server de un solo modelo, que ignora
        # el campo model y contesta con el suyo sin avisar). /models lista lo
        # que hay y, en llama-server, no despierta al modelo dormido.
        if (-not $Provider.NeedsKey) {
            $lista = $null
            $sr = New-Object System.IO.StreamReader($resp.GetResponseStream(), [Text.Encoding]::UTF8)
            try { $lista = ($sr.ReadToEnd() | ConvertFrom-Json).data } catch { } finally { $sr.Close() }
            if ($lista) {
                $m = @($lista | Where-Object { $_.id -ceq $Provider.Model -or @($_.aliases) -ccontains $Provider.Model })
                if ($m.Count -eq 0)             { $r.Estado = (L "contesta, pero no ofrece '$($Provider.Model)'" "answers, but does not offer '$($Provider.Model)'") }
                elseif ($m[0].status.value)     { $r.Estado = "OK ($($m[0].status.value))" }
            }
        }
        $resp.Close()
    }
    catch [System.Net.WebException] {
        $r.Estado = (Get-AIErrorText $_)
        # Igual que en Invoke-AIChat: si nadie escucha, decir como arrancarlo.
        if ($Provider.Hint -and $_.Exception.Status -eq [System.Net.WebExceptionStatus]::ConnectFailure) {
            $r.Estado = (L 'parado. ' 'stopped. ') + (Get-AIProviderHint $Provider)
        }
    }
    catch                           { $r.Estado = $_.Exception.Message }

    return [pscustomobject]$r
}

# ---------------------------------------------------------------------------
#  El contexto con que el servidor local arranco el modelo. De el salen los
#  topes de lo que viaja con una pregunta (fragmentos de documentos, texto de
#  las paginas de una busqueda): estan pensados para 4096 tokens y crecen con
#  el contexto. Se le pregunta al servidor en vez de apuntarlo en
#  providers.ps1 porque este cliente corre tambien en equipos cuyo servidor
#  tiene otro contexto, y porque asi basta con cambiarlo en un sitio.
# ---------------------------------------------------------------------------
$script:AIContextos = @{}

function Get-AIContextoDe {
    <#  El contexto por peticion, en tokens, del modelo $Model segun la lista
        de /v1/models ya leida; 0 si no lo dice. llama-server en modo router
        da los argumentos con que lanza cada modelo (status.args); con un
        solo modelo, meta.n_ctx. Ollama y los de internet no lo dicen.  #>
    param($Lista, [string]$Model)
    $m = @($Lista | Where-Object { $_.id -ceq $Model -or @($_.aliases) -ccontains $Model })
    if ($m.Count -eq 0) { return 0 }
    $ctx = 0; $par = 1; $n = 0
    $a = @($m[0].status.args)
    # -c en minuscula: -C es otra cosa (la mascara de nucleos).
    for ($i = 0; $i -lt $a.Count - 1; $i++) {
        if ($a[$i] -cin '--ctx-size', '-c') { if ([int]::TryParse([string]$a[$i + 1], [ref]$n)) { $ctx = $n } }
        elseif ($a[$i] -cin '--parallel', '-np') { if ([int]::TryParse([string]$a[$i + 1], [ref]$n) -and $n -gt 0) { $par = $n } }
    }
    # El contexto se reparte entre las peticiones simultaneas.
    if ($ctx -gt 0) { return [int][Math]::Floor($ctx / $par) }
    if ($m[0].meta -and [int]::TryParse([string]$m[0].meta.n_ctx, [ref]$n)) { return $n }
    return 0
}

function Get-AIContexto {
    <#  El contexto del modelo en el servidor de un proveedor local, o 0 si
        es de internet, no contesta o no lo dice. Se pregunta una vez por
        modelo y sesion; /models no despierta al modelo dormido. Si el
        servidor no contesta no se apunta nada y se vuelve a preguntar en la
        siguiente; por eso el plazo es de 1 s: un servidor en marcha contesta
        en milisegundos, y con uno parado no hay que alargar la espera del
        error que viene detras.  #>
    param($Provider, [string]$Model)
    if (-not $Model) { $Model = [string]$Provider.Model }
    if ($Provider.NeedsKey -or -not $Provider.BaseUrl -or -not $Model) { return 0 }
    $clave = "$($Provider.BaseUrl)|$Model"
    if ($script:AIContextos.ContainsKey($clave)) { return $script:AIContextos[$clave] }
    try {
        $url = ([string]$Provider.BaseUrl).TrimEnd('/') + '/models'
        $req = [System.Net.HttpWebRequest]::Create($url)
        $req.Timeout = 1000
        $k = [Environment]::GetEnvironmentVariable([string]$Provider.KeyVar, 'User')
        if ($Provider.KeyVar -and $k) { $req.Headers.Add('Authorization', "Bearer $($k.Trim())") }
        if ($url -match '^http://(localhost|127\.0\.0\.1)') { $req.Proxy = $null }
        $resp = $req.GetResponse()
        $sr = New-Object System.IO.StreamReader($resp.GetResponseStream(), [Text.Encoding]::UTF8)
        try { $ctx = Get-AIContextoDe ($sr.ReadToEnd() | ConvertFrom-Json).data $Model } finally { $sr.Close(); $resp.Close() }
        $script:AIContextos[$clave] = [int]$ctx
        return [int]$ctx
    } catch { return 0 }
}

function Get-AIHolgura {
    <#  Por cuanto se multiplican los topes pensados para 4096 tokens: 1 con
        ese contexto o si no se sabe, 2 con 8192. No pasa de 2: mas texto es
        mas tiempo de lectura, y solo esta medido hasta 8192 (2026-11-28,
        GTX 1650: pasados unos 6500 tokens la lectura baja de 300 a 190
        tokens/s).  #>
    param($Provider, [string]$Model)
    $ctx = Get-AIContexto $Provider $Model
    if ($ctx -le 4096) { return 1.0 }
    return [Math]::Min(2.0, $ctx / 4096.0)
}
