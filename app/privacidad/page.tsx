export const metadata = { title: 'Aviso de privacidad' };

export default function Privacidad() {
  return (
    <div className="wrap prose" style={{ paddingTop: 32 }}>
      <p className="notice notice-error">Borrador provisional. Hay que revisarlo con un gestor o con la AEPD antes de abrir la web al público.</p>
      <h1 style={{ fontSize: '2rem' }}>Aviso de privacidad</h1>
      <h2>Quién es el responsable</h2>
      <p>[Nombre y apellidos o razón social] · [Correo de contacto] · [Dirección]</p>
      <h2>Qué datos guardamos</h2>
      <p>Tu correo, el nombre que eliges, el equipo al que perteneces y tu posición, y las valoraciones que das y recibes. No pedimos edad, altura ni teléfono.</p>
      <h2>Para qué</h2>
      <p>Para que tu equipo pueda valorarse entre compañeros y ver su evolución. No hay anuncios ni se venden datos.</p>
      <h2>Quién ve qué</h2>
      <p>Los votos son secretos: nadie ve votos individuales, solo medias, y solo cuando hay votos suficientes. Tus compañeros de equipo ven tu nombre y tu posición.</p>
      <h2>Base legal</h2>
      <p>Tu consentimiento al crear la cuenta y unirte a un equipo con el código.</p>
      <h2>Cuánto tiempo</h2>
      <p>Mientras mantengas la cuenta. Si la borras, se borran tus datos personales.</p>
      <h2>Tus derechos</h2>
      <p>Acceder, rectificar, borrar tus datos y retirar el consentimiento escribiendo al contacto de arriba. Puedes reclamar ante la Agencia Española de Protección de Datos.</p>
      <h2>Menores</h2>
      <p>[Pendiente: edad mínima y consentimiento de los padres para menores de 14 años.]</p>
    </div>
  );
}
