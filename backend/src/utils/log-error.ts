// Anything shaped like a login token or a database URL with a password.
const SECRETS = /eyJ[\w-]+\.[\w-]+\.[\w-]+|postgres(ql)?:\/\/\S+/g;

/**
 * Logs an unexpected error on the server. Only these fields are written: never request
 * bodies or headers, nor the database's "detail", which can quote stored values.
 */
export const logError = (context: string, error: unknown) => {
  const { code, constraint, table, stack } = (error ?? {}) as {
    code?: string;
    constraint?: string;
    table?: string;
    stack?: string;
  };
  const database = [code && `code=${code}`, table && `table=${table}`, constraint && `constraint=${constraint}`]
    .filter(Boolean)
    .join(' ');
  const text = [context, database, stack ?? String(error)].filter(Boolean).join('\n');
  console.error(text.replace(SECRETS, '[hidden]'));
};
