# AI Agents VPS Kit

Быстрая настройка чистой Ubuntu 26.04 LTS (также совместимо с 24.04 LTS) VPS под персональное рабочее окружение с **Claude Code**, **OpenAI Codex CLI**, **Antigravity CLI (`agy`)** и постоянной сессией `tmux`.

## Быстрый старт (1 команда)

На чистой Ubuntu 26.04 LTS VPS под `root`:

```bash
curl -fsSL https://raw.githubusercontent.com/Georgvadis/ai-agents/main/setup.sh | sudo bash
```

Или локально из этого каталога:

```bash
sudo bash setup.sh
```

### Флаги запуска

| Флаг | По умолчанию | Описание |
|---|---|---|
| `--user <name>` | `dev` | Имя создаваемого рабочего пользователя (с `sudo`) |
| `--password <pass>` | автогенерация | Задать пароль вручную (по умолчанию генерируется случайный 20-символьный пароль) |
| `--reset-password` | выкл | Сгенерировать/обновить пароль, даже если пользователь уже существует |
| `--ssh-only` | выкл | Отключить вход по паролю в SSH (требует наличия SSH-ключа) |
| `--swap <size>` | `4G` | Размер swap-файла (`0` — отключить) |
| `--with-tailscale` | выкл | Установить Tailscale для приватного SSH без публичного порта |
| `--with-code-server` | выкл | Установить `code-server` (VS Code в браузере на `127.0.0.1:8080`) |
| `--no-docker` | выкл | Пропустить установку Docker |

Пример с опциями:

```bash
curl -fsSL https://raw.githubusercontent.com/Georgvadis/ai-agents/main/setup.sh | sudo bash -s -- --user alex --swap 4G --with-tailscale
```

## Автонастройка при создании VPS (`cloud-init.yaml`)

При покупке VPS (Hetzner, DigitalOcean, Vultr, Timeweb, Selectel) вставьте содержимое [cloud-init.yaml](./cloud-init.yaml) в поле **User Data / Cloud-init**, предварительно заменив `Georgvadis/ai-agents` на свой репозиторий. Лог установки на сервере пишется в `/var/log/ai-agents-setup.log`.

## Что устанавливается

* **Пользователь и безопасность:** не-root пользователь (`dev`) с автоматической генерацией надёжного пароля и готовым блоком `SSH / Login / Password` для передачи пользователю (плюс копирование SSH-ключей из `/root/.ssh/authorized_keys`), `ufw` (открыт только OpenSSH), `fail2ban` (под `systemd` journal + `ufw` для Ubuntu 26.04), `PermitRootLogin prohibit-password`. При необходимости можно запретить вход по паролю флагом `--ssh-only`.
* **Стек разработки:** `git`, `gh`, `tmux`, `ripgrep`, `jq`, `htop`, `build-essential`, `Node.js 24 LTS`, `Python 3 + uv`, `Docker`, `swap`.
* **AI CLI-агенты (в `$HOME` пользователя):**
  * `claude` (Claude Code — нативный установщик в `~/.local/bin/claude`)
  * `codex` (`@openai/codex` в `~/.npm-global`)
  * `agy` (Antigravity CLI — нативный установщик в `~/.local/bin/agy`)
  * `ai-update` — скрипт обновления всех трёх агентов одной командой.
* **Умный `tmux`:** при интерактивном входе по SSH автоматически подключается к сессии `main` (не срабатывает для `scp`, `rsync` и VS Code / Cursor Remote-SSH).

## Первый вход и авторизация подписок

1. Подключитесь к серверу:
   ```bash
   ssh dev@<IP_СЕРВЕРА>
   ```
2. Один раз авторизуйтесь в своих личных подписках (токены сохраняются в `~/.claude`, `~/.codex`, `~/.gemini`):
   ```bash
   claude
   codex
   agy
   ```
3. Для обновления всех агентов в будущем:
   ```bash
   ai-update
   ```

## Подключение с macOS и VS Code / Cursor

Добавьте в `~/.ssh/config` на Mac:

```sshconfig
Host ai-vps
  HostName <IP_СЕРВЕРА>
  User dev
  IdentityFile ~/.ssh/id_ed25519
  ServerAliveInterval 60
```

После этого можно:
* заходить из терминала: `ssh ai-vps`;
* открывать удалённые папки прямо в **VS Code** / **Cursor** через **Remote-SSH → `ai-vps`**.

## 4 полезные команды `tmux`

По умолчанию префикс — `Ctrl+b`:
* `Ctrl+b` затем `d` — отключиться от сессии (агенты продолжат работать в фоне).
* `Ctrl+b` затем `|` или `-` — разделить экран по вертикали / горизонтали.
* `Ctrl+b` затем `c` — создать новое окно; `Ctrl+b` + `1..9` — переключиться.
* Колёсико мыши — прокрутка истории вывода агентов (включена в [tmux.conf](./tmux.conf)).
