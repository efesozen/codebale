# Records docs/demo.gif with vhs (https://github.com/charmbracelet/vhs).
# Run from the repository root with codebale and git on PATH: vhs docs/demo.tape
# The setup is hidden; it builds a small project in a temporary directory and
# clones django for the timing at the end.

Output docs/demo.gif

Set Shell bash
Set FontSize 16
Set Width 1000
Set Height 460
Set Padding 20
Set TypingSpeed 35ms
Set Theme "Catppuccin Mocha"

Hide
Type "export PS1='$ ' && cd $(mktemp -d) && mkdir -p acme-api/src acme-api/node_modules/left-pad && cd acme-api"
Enter
Type `printf '# acme-api\n\nOrders service.\n' > README.md && printf '{ \"name\": \"acme-api\" }\n' > package.json`
Enter
Type `printf 'import { config } from \"./config\";\n\nexport function start() {\n  return config.region;\n}\n' > src/server.ts`
Enter
Type `printf 'export const config = {\n  region: \"eu-west-1\",\n  accessKey: \"%s\",\n};\n' "AKIA""Z7Q4N2XW5RT8YB3K" > src/config.ts`
Enter
Type `printf 'DB_PASSWORD=hunter2\n' > .env && printf 'module.exports = 1;\n' > node_modules/left-pad/index.js && printf '\x89PNG\r\n\x1a\n\0' > logo.png`
Enter
Type "git clone -q --depth 1 https://github.com/django/django.git ../django && cd .. && codebale django -q -o /dev/null && clear"
Enter
Wait@180s /^\$\s*$/
Show

Type "ls -A acme-api"
Sleep 400ms
Enter
Sleep 2s

Type "codebale acme-api --list"
Sleep 400ms
Enter
Sleep 3s

Type `codebale acme-api -q -o context.xml && grep -A3 'config.ts"' context.xml`
Sleep 400ms
Enter
Sleep 4s

Type "clear"
Enter
Type "codebale django -i 'django/db/' -t 50k -o db.xml"
Sleep 400ms
Enter
Sleep 3s

Type "time codebale django -o django.xml"
Sleep 400ms
Enter
Sleep 5s
