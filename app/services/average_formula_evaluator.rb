# Avalia a fórmula cadastrada no i-Educar (Se, Et, Rc, En, RSP...).
# A expressão vem da regra de avaliação e só aceita os símbolos da fórmula.
class AverageFormulaEvaluator
  TOKEN_PATTERN = /
    RSPM(?:10|[1-9])|
    RSPS(?:10|[1-9])|
    RSP(?:10|[1-9])|
    E(?:10|[1-9])|
    C(?:10|[1-9])|
    Se|Et|Rc|
    \d+(?:\.\d+)?|
    [()+\*\/?:<>-]|
    x
  /x

  def initialize(expression, replace_lowest_score: false)
    @expression = expression.to_s
    @replace_lowest_score = replace_lowest_score
  end

  def evaluate(values)
    return if @expression.to_s.strip.empty?

    prepared = stringify_keys(values)
    prepared = replace_lowest_stage(prepared) if @replace_lowest_score && numeric?(prepared['Rc'])

    tokens = tokenize(@expression)
    return if tokens.nil? || tokens.empty?

    parser = Parser.new(tokens, prepared)
    result = parser.parse_expression
    return if parser.failed? || !parser.finished?
    return unless result.is_a?(Numeric) && result.finite?

    result.to_f
  rescue StandardError => error
    Rails.logger.warn("Fórmula de média inválida (#{@expression}): #{error.message}")
    nil
  end

  private

  def stringify_keys(values)
    values.each_with_object({}) do |(key, value), hash|
      hash[key.to_s] = value
    end
  end

  def replace_lowest_stage(values)
    lowest_key = nil

    values.keys.select { |key| key =~ /\AE(?:10|[1-9])\z/ }.sort_by { |key| -key[1..-1].to_i }.each do |key|
      next unless numeric?(values[key])

      if lowest_key.nil? || values[key].to_f < values[lowest_key].to_f
        lowest_key = key
      end
    end

    return values if lowest_key.nil?
    return values unless values['Rc'].to_f > values[lowest_key].to_f

    values.merge(lowest_key => values['Rc'])
  end

  def tokenize(expression)
    normalized = expression.to_s.gsub('x', '*')
    tokens = []
    scanner = normalized.gsub(/\s+/, '')
    index = 0

    while index < scanner.length
      match = TOKEN_PATTERN.match(scanner[index..-1])
      return if match.nil? || match.begin(0) != 0

      tokens << match[0]
      index += match[0].length
    end

    tokens
  end

  def numeric?(value)
    value.is_a?(Numeric) || value.to_s =~ /\A-?\d+(?:\.\d+)?\z/
  end

  class Parser
    def initialize(tokens, values)
      @tokens = tokens
      @values = values
      @index = 0
      @failed = false
    end

    def failed?
      @failed
    end

    def finished?
      @index >= @tokens.length
    end

    def parse_expression
      parse_ternary
    end

    private

    def parse_ternary
      condition = parse_comparison
      return condition unless current == '?'

      consume('?')
      when_true = parse_ternary
      consume(':')
      when_false = parse_ternary
      truthy?(condition) ? when_true : when_false
    end

    def parse_comparison
      left = parse_addition
      while ['>', '<'].include?(current)
        operator = consume_current
        right = parse_addition
        left = operator == '>' ? (left.to_f > right.to_f ? 1 : 0) : (left.to_f < right.to_f ? 1 : 0)
      end
      left
    end

    def parse_addition
      left = parse_multiplication
      while ['+', '-'].include?(current)
        operator = consume_current
        right = parse_multiplication
        left = operator == '+' ? left.to_f + right.to_f : left.to_f - right.to_f
      end
      left
    end

    def parse_multiplication
      left = parse_unary
      while ['*', '/'].include?(current)
        operator = consume_current
        right = parse_unary
        if operator == '*'
          left = left.to_f * right.to_f
        else
          if right.to_f.zero?
            @failed = true
            return 0
          end
          left = left.to_f / right.to_f
        end
      end
      left
    end

    def parse_unary
      if current == '-'
        consume('-')
        return -parse_unary.to_f
      end

      parse_primary
    end

    def parse_primary
      token = current
      if token == '('
        consume('(')
        value = parse_expression
        consume(')')
        return value
      end

      consume_current
      return token.to_f if token =~ /\A\d+(?:\.\d+)?\z/

      value = @values[token]
      value.nil? ? 0.0 : value.to_f
    end

    def current
      @tokens[@index]
    end

    def consume(expected)
      if current != expected
        @failed = true
        return
      end

      @index += 1
    end

    def consume_current
      token = current
      @index += 1
      token
    end

    def truthy?(value)
      value.to_f != 0
    end
  end
end
