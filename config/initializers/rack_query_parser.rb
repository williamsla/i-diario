# frozen_string_literal: true

# A frequência em lote envia um campo por aluno, aula e dia. Uma turma com
# vários horários em até 15 dias ultrapassa o padrão do Rack (4096 parâmetros
# ou 4 MB). Nesse caso o parser falha, o Rack não lê `_method=put` e a
# requisição chega como POST em uma rota que só aceita PUT.
params_limit = Integer(ENV.fetch('RACK_QUERY_PARSER_PARAMS_LIMIT', 131_072))
bytesize_limit = Integer(ENV.fetch('RACK_QUERY_PARSER_BYTESIZE_LIMIT', 16_777_216))

Rack::Utils.default_query_parser = Rack::QueryParser.make_default(
  Rack::Utils.key_space_limit,
  Rack::Utils.param_depth_limit,
  params_limit: params_limit,
  bytesize_limit: bytesize_limit
)
