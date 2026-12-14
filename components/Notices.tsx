export default function Notices({ error, aviso }: { error?: string; aviso?: string }) {
  return (
    <>
      {error ? <p className="notice notice-error" role="alert">{error}</p> : null}
      {aviso ? <p className="notice notice-ok" role="status">{aviso}</p> : null}
    </>
  );
}
