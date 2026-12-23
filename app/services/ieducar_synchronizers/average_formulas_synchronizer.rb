class AverageFormulasSynchronizer < BaseSynchronizer
  def synchronize!
    payload = api.fetch['formulas-media']
    return if payload.blank?

    update_average_formulas(HashDecorator.new(payload))
  rescue IeducarApi::Base::ApiError => error
    # A API antiga ainda não expõe as fórmulas. A regra de avaliação segue
    # sincronizando e o cálculo usa a fórmula quando ela chegar.
    Rails.logger.warn("Fórmulas de média não sincronizadas: #{error.message}")
  end

  private

  def api_class
    IeducarApi::AverageFormulas
  end

  def update_average_formulas(average_formulas)
    Array(average_formulas).each do |formula_record|
      next if formula_record.id.blank? || formula_record.formula_media.blank?

      AverageFormula.find_or_initialize_by(api_code: formula_record.id).tap do |formula|
        formula.name = formula_record.nome
        formula.expression = formula_record.formula_media
        formula.formula_type = formula_record.tipo_formula
        formula.replace_lowest_score = truthy?(formula_record.substitui_menor_nota_rc)
        formula.save! if formula.changed?
      end
    end
  end

  def truthy?(value)
    ['1', 't', 'true', 'T', 'TRUE'].include?(value.to_s)
  end
end
