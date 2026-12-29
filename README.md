# Gerenciador de Serviços

Programa com janela para ver e controlar os serviços **de terceiros** do Windows: o que está rodando, quanta memória usa e o que pode deixar de iniciar com o computador.

Serviços do Windows, do Windows Defender e do Kaspersky ficam fora da lista e não podem ser alterados.

## Requisitos

- Windows com PowerShell 5.1 (já vem no Windows 10 e 11)
- Permissão de administrador para usar a janela

Não precisa instalar nada.

## Como usar

1. Baixe os dois arquivos do programa e deixe-os na mesma pasta.
2. Abra `Abrir Gerenciador.bat` e aceite o pedido de administrador.
3. Selecione um ou mais serviços (Ctrl ou Shift para vários) e clique na ação.

| Botão | O que faz |
|---|---|
| **Iniciar** | Inicia o serviço. Se estiver desabilitado, muda para Manual antes. |
| **Parar** | Para o serviço agora. Se for Automático, ele volta quando o Windows reiniciar. |
| **Desabilitar** | Para o serviço e impede que ele inicie. Pede confirmação. |
| **Manual** | Não inicia com o Windows, mas um app pode iniciá-lo quando precisar. |
| **Automático** | Inicia junto com o Windows. |
| **Restaurar original** | Volta à inicialização registrada no backup e inicia o serviço, se ele estava em execução. Pede confirmação. |
| **Atualizar** (ou F5) | Recarrega a lista. |
| **Abrir backup/log** | Abre a pasta com o backup e o registro de ações. |

Use o campo **Filtrar** para buscar por nome, categoria, importância ou caminho, e **Só em execução** para esconder os parados.

As colunas **Importância** e **Sugestão** são só orientação: o programa nunca muda nada sozinho.

### Só listar, sem alterar nada

Para ver a lista no console, sem abrir a janela:

```powershell
powershell -NoProfile -ExecutionPolicy Bypass -File .\GerenciadorServicos.ps1 -ListOnly
```

## Segurança

- **Serviços protegidos:** a proteção é checada na lista e de novo antes de cada ação.
- **Serviços dependentes:** parar um serviço também para os que dependem dele. Se algum deles for protegido, a ação é bloqueada.
- **Backup:** o estado de cada serviço é guardado na primeira vez que a janela o lista.

"Restaurar original" age só nos serviços selecionados. Se um deles estiver rodando, continua rodando: só a inicialização muda. Se parar um serviço derrubou outros, selecione-os também ao restaurar.

## Onde ficam os dados

Em `%LOCALAPPDATA%\GerenciadorServicos`:

- `backup-original.json`: estado original dos serviços. Se apagar este arquivo, o estado atual passa a ser o "original".
- `log.txt`: data, ação e resultado de cada operação.

## Problemas comuns

- **A janela não abre:** confira se o pedido de administrador foi aceito e veja o `log.txt`.
- **Um serviço não aparece:** ele provavelmente é protegido ou tem o executável dentro da pasta do Windows.
- **"Operação bloqueada":** o serviço é protegido, ou pará-lo derrubaria um serviço protegido. A mensagem diz qual é o caso.

## Para quem vai mexer no código

Veja o [CONTEXT.md](CONTEXT.md).
