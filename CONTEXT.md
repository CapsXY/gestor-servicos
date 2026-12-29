# Contexto do projeto (para IA e desenvolvedores)

Leia antes de alterar o código. O uso do programa está no [README.md](README.md).

## Resumo

Aplicativo de um único script PowerShell com interface Windows Forms. Lista os serviços de terceiros do Windows e permite iniciar, parar, mudar a inicialização e restaurar o estado original. É de uso pessoal: as sugestões foram feitas para a máquina do autor.

| Arquivo | Papel |
|---|---|
| `GerenciadorServicos.ps1` | Programa inteiro: regras, acesso aos serviços e janela |
| `Abrir Gerenciador.bat` | Abre o script com o console oculto |

Não há dependências externas, build, testes automatizados nem CI.

## Regras que não podem ser quebradas

1. **Nunca alterar serviço protegido.** `Test-Protected` é a única fonte dessa regra: executável dentro de `C:\Windows`, nome em `$ProtectedNames` ou texto que casa com `$ProtectedPattern`.
2. **Toda ação passa por `Invoke-OnSelected`**, que chama `Assert-Allowed` para cada serviço antes de agir.
3. **Nunca chamar `Stop-Service` direto.** Use `Stop-ManagedService`: `-Force` também para os dependentes, e a função bloqueia se algum dependente ativo for protegido ou não puder ser identificado.
4. **O backup nunca sobrescreve uma entrada existente.** Ele registra o primeiro estado visto.
5. **O programa não altera serviços sozinho.** Sugestões são só texto; ações destrutivas em massa (Desabilitar, Restaurar) pedem confirmação.
6. **`-ListOnly` não altera nada**, nem grava backup.

## Fluxo

1. Sem administrador e sem `-ListOnly`, o script se reabre elevado e encerra a instância atual.
2. Com `-ListOnly`, imprime a tabela e sai antes de carregar o Windows Forms.
3. Na janela, `Update-Grid` chama `Get-ManagedServices`, depois `Update-Backup`, e preenche a `DataTable` ligada à grade.
4. Um botão chama `Invoke-OnSelected`, que valida, executa, grava no log, recarrega a grade e mostra as falhas juntas no fim.

## Funções principais

| Função | Responsabilidade |
|---|---|
| `Get-ExePath` | Extrai o executável do `PathName` do serviço |
| `Test-Protected` | Diz se um `Win32_Service` é protegido |
| `Get-Hint` | Retorna `@(Categoria, Importância, Sugestão)` |
| `Get-ManagedServices` | Lista os serviços permitidos |
| `Update-Backup` | Acrescenta serviços novos ao backup |
| `Assert-Allowed` | Busca o serviço e lança erro se for protegido |
| `Stop-ManagedService` | Para o serviço após checar os dependentes |
| `Set-StartMode` | Muda a inicialização com `sc.exe config` |
| `Restore-Original` | Restaura a inicialização e inicia, se estava em execução |
| `Invoke-OnSelected` | Executa uma ação nos serviços selecionados |

## Dados

### Dois formatos de objeto

- **Item da lista** (`Get-ManagedServices`): propriedades em português, como `Nome`, `Exibicao`, `Estado`, `Inicio`, `RamMB` e `ScMode`.
- **Serviço nas ações** (o `$s` dos botões): `Win32_Service` original, com `Name`, `State` e `StartMode`.

### Modos de inicialização

`ScMode` usa os valores do `sc.exe`:

| `ScMode` | Na tela |
|---|---|
| `auto` | Automático |
| `delayed-auto` | Automático (atrasado) |
| `demand` | Manual |
| `disabled` | Desabilitado |

### Backup

`%LOCALAPPDATA%\GerenciadorServicos\backup-original.json`, com o nome do serviço como chave. Os dois formatos podem existir no mesmo arquivo e precisam continuar funcionando:

```json
{
  "ServicoNovo": { "Inicio": "demand", "EmExecucao": true },
  "ServicoAntigo": "auto"
}
```

O valor em texto é o formato antigo, que não guardava se o serviço estava em execução. Nele, `Restore-Original` supõe que `auto` e `delayed-auto` estavam.

## Classificação (`Get-Hint`)

- **Regra do autor:** o que está Automático é importante. Serviço desconhecido em `auto` ou `delayed-auto` recebe "Importante / Manter Automático"; os demais, "Opcional / Manual".
- O texto testado é `Nome + Nome de exibição + caminho do executável`.
- **A ordem importa:** a primeira regra que casa vence. Regras específicas vêm antes das genéricas, e `Update|Updater` fica perto do fim.
- **Cuidado com termos curtos:** use `\b` e, se preciso, `(?-i:...(?![a-z]))`. Sem isso, `Logi` casa com "Technologies" e `Origin` com "Original".

## Convenções

- Compatível com **PowerShell 5.1**: não use `??`, `?.`, operador ternário nem `&&`.
- O `.ps1` é **UTF-8 com BOM**. Sem o BOM, o PowerShell 5.1 estraga os acentos.
- O `.bat` usa só ASCII, por isso não tem acentos.
- Textos da tela, comentários e commits em português. Funções no padrão `Verbo-Substantivo` em inglês.
- `$ErrorActionPreference = 'Stop'`. As ações sinalizam falha com `throw`; `Invoke-OnSelected` captura e mostra.
- Manter tudo em um arquivo, sem dependências, para o programa continuar portátil.

## Limitações conhecidas

- A RAM é a do processo. Serviços que dividem um processo mostram o mesmo valor, e o total da barra de status o soma mais de uma vez.
- Se o administrador que aprova a elevação for outra conta, backup e log ficam no `%LOCALAPPDATA%` dela.
- O botão Automático sempre define `auto`; só Restaurar volta para `delayed-auto`.
- "Restaurar original" não para serviços nem inclui os dependentes que foram parados junto.

## Como testar

O programa só roda no Windows. Em Linux ou macOS, com PowerShell 7, dá para testar a lógica:

1. Verifique a sintaxe com `[System.Management.Automation.Language.Parser]::ParseFile(...)`.
2. Extraia as funções pela AST, sem executar o script inteiro.
3. Substitua `Get-CimInstance`, `Get-Service`, `Start-Service`, `Stop-Service` e `Set-StartMode` por versões simuladas.

Isso não valida a janela nem a compatibilidade com o 5.1. Confira no Windows:

- a lista com `-ListOnly`;
- parar, desabilitar e restaurar um serviço opcional;
- o bloqueio ao parar um serviço com dependente protegido;
- o filtro e o F5 com o foco na lista.
