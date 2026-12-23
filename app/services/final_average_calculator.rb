# Média final da disciplina com a fórmula da regra de avaliação do i-Educar.
# Sem recuperação final, usa a fórmula de média. Com recuperação final, usa a
# fórmula de recuperação, por exemplo (Rc * 0.4) + (Se / Et * 0.6).
class FinalAverageCalculator
  Result = Struct.new(:stage_average, :final_average, :formula)

  def initialize(classroom:, exam_rule:, step_scores:, step_recoveries: {}, final_recovery: nil, student_id: nil, discipline_id: nil, steps: [])
    @classroom = classroom
    @exam_rule = exam_rule
    @step_scores = Array(step_scores)
    @step_recoveries = step_recoveries || {}
    @final_recovery = final_recovery
    @student_id = student_id
    @discipline_id = discipline_id
    @steps = Array(steps)
  end

  def calculate
    rule = AverageFormulaResolver.ensure_for(@exam_rule)
    values = formula_values(rule)
    stage_average = values['Et'].to_f.zero? ? nil : values['Se'].to_f / values['Et'].to_f

    formula = formula_for(rule)
    raw = if formula.present?
            AverageFormulaEvaluator.new(
              formula,
              replace_lowest_score: use_recovery_formula?(rule) && rule.recovery_formula_replaces_lowest?
            ).evaluate(values)
          end
    raw = stage_average if raw.nil?

    Result.new(
      round_score(stage_average),
      round_score(raw),
      formula
    )
  end

  def stage_average
    calculate.stage_average
  end

  def final_average
    calculate.final_average
  end

  private

  def formula_for(rule)
    return if rule.blank?

    if use_recovery_formula?(rule)
      rule.recovery_formula_expression
    else
      rule.average_formula_expression
    end
  end

  def use_recovery_formula?(rule)
    @final_recovery.present? && rule.present? && rule.recovery_formula_expression.present?
  end

  def formula_values(rule)
    scores = prepared_step_scores(rule)
    values = {
      'Et' => scores.size,
      'Se' => 0.0
    }

    scores.each_with_index do |score, index|
      number = index + 1
      values["E#{number}"] = score.to_f
      values["C#{number}"] = 1
      values['Se'] += score.to_f
    end

    values['Rc'] = @final_recovery.to_f if @final_recovery.present?
    if specific_recovery?(rule)
      apply_specific_recoveries(rule, values)
    elsif semestral_recovery?
      apply_semestral_recoveries(values)
    end
    values
  end

  def prepared_step_scores(rule)
    @step_scores.each_with_index.map do |score, index|
      next score.to_f if specific_recovery?(rule) || semestral_recovery?

      recovery = recovery_for_step(index)
      adjusted_recovery = complementary_recovery(recovery, index)
      SchoolTermAverageCalculator.new(@classroom).calculate(score, adjusted_recovery).to_f
    end
  end

  def specific_recovery?(rule)
    rule.present? && rule.recovery_type.to_i == RecoveryTypes::SPECIFIC && rule.recovery_exam_rules.any?
  end

  def semestral_recovery?
    GeneralConfiguration.semestral_recovery? && @steps.size > 1
  end

  def recovery_for_step(index)
    step = @steps[index]
    return recovery_value(index) if step.blank?

    number = step.step_number
    return recovery_value(number) if recovery_key?(number)

    recovery_value(number.to_s)
  end

  def recovery_key?(key)
    @step_recoveries.key?(key)
  end

  def recovery_value(key)
    @step_recoveries[key]
  end

  def complementary_recovery(recovery, index)
    return recovery if recovery.blank? || @student_id.blank? || @discipline_id.blank?

    step = @steps[index]
    return recovery if step.blank?

    ComplementaryExamCalculator.new(
      [AffectedScoreTypes::STEP_RECOVERY_SCORE, AffectedScoreTypes::BOTH],
      @student_id,
      @discipline_id,
      @classroom.id,
      step
    ).calculate(recovery)
  rescue StandardError
    recovery
  end

  def apply_specific_recoveries(rule, values)
    return unless specific_recovery?(rule)

    values['Se'] = 0.0
    rules = rule.recovery_exam_rules.sort_by { |item| item.steps.map(&:to_i).max.to_i }

    rules.each_with_index do |recovery_rule, index|
      position = index + 1
      stages = recovery_rule.steps.map(&:to_i)
      stage_sum = stages.inject(0.0) { |sum, stage| sum + values["E#{stage}"].to_f }
      stage_count = stages.size
      stage_count = 1 if stage_count.zero?
      stage_average = stage_sum / stage_count
      recovery = recovery_for_specific_rule(stages)

      if recovery.present?
        values["RSP#{position}"] = recovery.to_f
        recovered_average = (stage_average + recovery.to_f) / 2.0
        replace_lowest = recovery_rule.replace_lowest_score

        if !replace_lowest
          values['Se'] += recovery.to_f
        elsif recovery.to_f > stage_average
          values['Se'] += recovery.to_f * stage_count
        else
          values['Se'] += stage_sum
        end

        if !replace_lowest || recovered_average > stage_average
          values["RSPM#{position}"] = recovered_average
        else
          values["RSPM#{position}"] = stage_average
        end

        values["RSPM#{position}"] = stage_average if values["RSPM#{position}"].to_f <= stage_average && semester_pair?(stages)

        if !replace_lowest || recovery.to_f > stage_sum
          values["RSPS#{position}"] = recovery.to_f
        else
          values["RSPS#{position}"] = stage_sum
        end
      else
        values['Se'] += stage_sum
        values["RSPM#{position}"] = stage_average
        values["RSPS#{position}"] = stage_sum
      end
    end
  end

  def apply_semestral_recoveries(values)
    values['Se'] = 0.0

    semestral_groups.each_with_index do |indexes, index|
      position = index + 1
      stage_sum = indexes.inject(0.0) { |sum, step_index| sum + values["E#{step_index + 1}"].to_f }
      stage_count = indexes.size
      stage_count = 1 if stage_count.zero?
      stage_average = stage_sum / stage_count
      recovery = recovery_for_step(indexes.last)
      recovered_average = stage_average

      if recovery.present?
        values["RSP#{position}"] = recovery.to_f
        recovered_average = (stage_average + recovery.to_f) / 2.0 if recovery.to_f > stage_average
        values["RSPS#{position}"] = recovery.to_f > stage_sum ? recovery.to_f : stage_sum
      else
        values["RSPS#{position}"] = stage_sum
      end

      values["RSPM#{position}"] = recovered_average
      values['Se'] += recovered_average * stage_count
    end
  end

  def semestral_groups
    if @steps.size == 2
      [[0, 1]]
    else
      first_count = (@steps.size.to_f / 2).ceil
      [
        (0...first_count).to_a,
        (first_count...@steps.size).to_a
      ].reject(&:blank?)
    end
  end

  def recovery_for_specific_rule(stages)
    last_stage = stages.max
    return recovery_value(last_stage) if recovery_key?(last_stage)
    return recovery_value(last_stage.to_s) if recovery_key?(last_stage.to_s)

    nil
  end

  def semester_pair?(stages)
    stages.sort == [1, 2] || stages.sort == [3, 4]
  end

  def round_score(score)
    return if score.nil?
    return score if @steps.blank?

    ScoreRounder.new(@classroom, RoundedAvaliations::NUMERICAL_EXAM, @steps.last).round(score)
  end
end
