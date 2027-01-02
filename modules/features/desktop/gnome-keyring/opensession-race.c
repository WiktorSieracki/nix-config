/* Usage: race THREADS ROUNDS
 *
 * Every round opens its own connection to the session bus and asks for a
 * Secret Service session straight away, before the daemon has had time to
 * register the new client. Exits 1 if any call failed. */
#include <gio/gio.h>
#include <stdlib.h>

static gint failed;

static gpointer
worker (gpointer rounds)
{
	const gchar *address = g_getenv ("DBUS_SESSION_BUS_ADDRESS");

	for (int i = 0; i < GPOINTER_TO_INT (rounds); i++) {
		g_autoptr (GError) error = NULL;
		g_autoptr (GVariant) reply = NULL;
		g_autoptr (GDBusConnection) bus = g_dbus_connection_new_for_address_sync (
			address,
			G_DBUS_CONNECTION_FLAGS_AUTHENTICATION_CLIENT |
			G_DBUS_CONNECTION_FLAGS_MESSAGE_BUS_CONNECTION,
			NULL, NULL, &error);

		if (bus != NULL)
			reply = g_dbus_connection_call_sync (
				bus, "org.freedesktop.secrets", "/org/freedesktop/secrets",
				"org.freedesktop.Secret.Service", "OpenSession",
				g_variant_new ("(sv)", "plain", g_variant_new_string ("")),
				NULL, G_DBUS_CALL_FLAGS_NONE, 10000, NULL, &error);
		if (reply == NULL && g_atomic_int_add (&failed, 1) == 0)
			g_printerr ("first failure: %s\n", error->message);
	}
	return NULL;
}

int
main (int argc, char **argv)
{
	int threads = atoi (argv[1]), rounds = atoi (argv[2]);
	GThread **pool = g_new0 (GThread *, threads);

	for (int i = 0; i < threads; i++)
		pool[i] = g_thread_new (NULL, worker, GINT_TO_POINTER (rounds));
	for (int i = 0; i < threads; i++)
		g_thread_join (pool[i]);
	g_print ("calls: %d, failed: %d\n", threads * rounds, failed);
	return failed != 0;
}
