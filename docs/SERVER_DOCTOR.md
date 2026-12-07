# Server Doctor: HTTP-диагностика

По явному запросу HEAD / через уже разрешённый numeric loopback SSH tunnel. Только текущий local port из ConnectionModel; не принимает произвольные URL/hosts. Ephemeral URLSession без cookies/cache/credential store, redirect запрещён. Ответ проверяется по headers, тело не читается, session отменяется после ответа. Один запрос, timeout 6 s, отмена при закрытии экрана/смене SSH epoch/tunnel. Полученный HTTP status означает ответ сервера, даже 4xx/5xx; network error не доказывает конкретный конфликт порта/смерть процесса. HEAD 405/501 честно указывает ограничение метода без GET fallback. Вывод: transport/tunnel state, status, время до headers (не ping), рекомендации. История только RAM, headers/URL paths/bodies не журналируются. Без исправлений системной конфигурации.

Это первый блок, не полный process/port-conflict Doctor. Сборки, policy tests, Simulator UI и физический localhost test нужны отдельно.
