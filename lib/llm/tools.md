# shell
Execute an Inferno sh command in the current 9P namespace and return combined stdout and stderr. Use single quotes '...' for strings containing '=' or '#'.

```json
{"type":"object",
 "properties":{"command":{"type":"string","description":"Inferno sh command to execute"},
               "timeout":{"type":"integer","description":"Optional timeout in seconds; 0 = no timeout"}},
 "required":["command"]}
```
