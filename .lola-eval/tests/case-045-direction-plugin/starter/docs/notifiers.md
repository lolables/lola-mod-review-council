# Notifiers

Every event is passed to each notifier registered with `notify.register`.
Ship a notifier as its own package so the core stays free of service clients.
