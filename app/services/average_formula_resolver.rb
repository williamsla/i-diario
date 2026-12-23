# Busca no i-Educar a fórmula ligada à regra quando ela ainda não foi sincronizada.
class AverageFormulaResolver
  def self.ensure_for(exam_rule)
    new(exam_rule).ensure_for
  end

  def initialize(exam_rule)
    @exam_rule = exam_rule
  end

  def ensure_for
    return @exam_rule if @exam_rule.blank?
    return @exam_rule if @exam_rule.recovery_formula_expression.present? || @exam_rule.average_formula_expression.present?

    ReportQueryCache.fetch([:average_formula_resolver, @exam_rule.id]) do
      refresh_from_ieducar
      true
    end
    @exam_rule.reload if @exam_rule.persisted?
    @exam_rule
  rescue StandardError => error
    Rails.logger.warn("Não foi possível buscar a fórmula de média no i-Educar: #{error.message}")
    @exam_rule
  end

  private

  def refresh_from_ieducar
    configuration = IeducarApiConfiguration.current
    return if configuration.url.blank? || configuration.token.blank?

    sync_formulas(configuration)
    sync_exam_rule_formula(configuration)
  end

  def sync_formulas(configuration)
    payload = IeducarApi::AverageFormulas.new(configuration.to_api, true).fetch['formulas-media']
    Array(payload).each do |formula_record|
      formula_record = formula_record.with_indifferent_access
      next if formula_record[:id].blank? || formula_record[:formula_media].blank?

      AverageFormula.find_or_initialize_by(api_code: formula_record[:id]).tap do |formula|
        formula.name = formula_record[:nome]
        formula.expression = formula_record[:formula_media]
        formula.formula_type = formula_record[:tipo_formula]
        formula.replace_lowest_score = truthy?(formula_record[:substitui_menor_nota_rc])
        formula.save! if formula.changed?
      end
    end
  rescue IeducarApi::Base::ApiError => error
    Rails.logger.warn("Fórmulas de média indisponíveis no i-Educar: #{error.message}")
  end

  def sync_exam_rule_formula(configuration)
    return if @exam_rule.api_code.blank?

    rules = IeducarApi::ExamRules.new(configuration.to_api, true).fetch['regras']
    record = Array(rules).map { |rule| rule.with_indifferent_access }.detect do |rule|
      rule[:id].to_s == @exam_rule.api_code.to_s
    end
    return if record.blank?

    @exam_rule.formula_media_api_code = record[:formula_media_id]
    @exam_rule.formula_recovery_api_code = record[:formula_recuperacao_id]
    @exam_rule.average_formula = record[:formula_media]
    @exam_rule.recovery_formula = record[:formula_recuperacao]
    @exam_rule.recovery_formula_replace_lowest = truthy?(record[:substitui_menor_nota_rc])
    @exam_rule.save! if @exam_rule.changed?
  end

  def truthy?(value)
    ['1', 't', 'true', 'T', 'TRUE'].include?(value.to_s)
  end
end
