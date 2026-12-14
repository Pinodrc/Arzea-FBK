-- ============================================================
--  Arzea - migracion 0002: plantillas de ejes y posiciones (datos)
--  Se pueden editar sin tocar el codigo.
-- ============================================================

insert into public.axis_templates (key, name) values
  ('campo',  'Jugador de campo'),
  ('libero', 'Libero');

insert into public.positions (key, label, plural, sort, axis_template) values
  ('polivalente', 'Polivalente', 'Polivalentes', 1, 'campo'),
  ('colocador',   'Colocador',   'Colocadores',  2, 'campo'),
  ('receptor',    'Receptor',    'Receptores',   3, 'campo'),
  ('opuesto',     'Opuesto',     'Opuestos',     4, 'campo'),
  ('central',     'Central',     'Centrales',    5, 'campo'),
  ('libero',      'Líbero',      'Líberos',      6, 'libero');

insert into public.axes (template_key, sort, key, label, low, high) values
  ('campo', 1, 'salto',      'Salto',      'Apenas despega del suelo', 'Salta muy alto y llega por encima de la red'),
  ('campo', 2, 'potencia',   'Potencia',   'Golpea sin fuerza y la defensa rival lo controla fácil', 'Remata con mucha fuerza y cuesta muchísimo defenderlo'),
  ('campo', 3, 'bloqueo',    'Bloqueo',    'Casi nunca llega a tocar el balón en el bloqueo', 'Bloquea con buen tiempo y manos firmes; frena ataques y puntúa'),
  ('campo', 4, 'recepcion',  'Recepción',  'Recibe el saque sin control y el balón se va', 'Recibe casi siempre el balón perfecto para colocar'),
  ('campo', 5, 'saque',      'Saque',      'Le cuesta meter el balón en el campo', 'Saca con fuerza y colocación; incomoda al rival y puntúa'),
  ('campo', 6, 'recursos',   'Recursos',   'Se queda sin soluciones cuando el balón sale mal', 'Siempre encuentra una salida, incluso en balones imposibles'),
  ('campo', 7, 'colocacion', 'Colocación', 'Pases imprecisos que obligan a atacar mal', 'Deja el balón perfecto al rematador aunque llegue mal'),
  ('campo', 8, 'tecnica',    'Técnica',    'Gestos poco pulidos y errores básicos', 'Gestos limpios y consistentes en todos los fundamentos'),

  ('libero', 1, 'recepcion',     'Recepción',            'Recibe el saque sin control y el balón se va', 'Recibe casi siempre el balón perfecto para colocar'),
  ('libero', 2, 'defensa',       'Defensa',              'Le cuesta levantar balones de ataque', 'Levanta ataques fuertes y deja el balón jugable'),
  ('libero', 3, 'tecnica',       'Técnica',              'Gestos poco pulidos y errores básicos', 'Gestos limpios y consistentes en todos los fundamentos'),
  ('libero', 4, 'posicionamiento','Posicionamiento',     'Suele estar mal colocado y llega tarde', 'Siempre está en el sitio justo antes de que caiga el balón'),
  ('libero', 5, 'recursos',      'Recursos',             'Se queda sin soluciones cuando el balón sale mal', 'Siempre encuentra una salida, incluso en balones imposibles'),
  ('libero', 6, 'vision',        'Visión de campo',      'Solo ve el balón y no lee el juego rival', 'Ve toda la pista y avisa de bloqueos, huecos y cambios'),
  ('libero', 7, 'anticipacion',  'Anticipación',         'Reacciona cuando el balón ya está encima', 'Se adelanta a la jugada antes de que ocurra'),
  ('libero', 8, 'reaccion',      'Reacción y movilidad', 'Lento para arrancar y desplazarse', 'Explosivo y ágil; llega a balones que parecen perdidos');
