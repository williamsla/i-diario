# frozen_string_literal: true

# Média final da etapa vinda do i-Educar. Não substitui as notas de cada avaliação.
class StudentStepAverage < ApplicationRecord
  SOURCE_IEDUCAR = 'ieducar'

  belongs_to :student
  belongs_to :classroom
  belongs_to :discipline

  validates :step_number, :year, :average, :source, presence: true

  def self.keep_ieducar!(student:, classroom:, discipline:, step:, average:)
    return if average.nil?

    classroom = resolve_classroom(classroom)
    discipline_id = resolve_id(discipline)
    rounded = round_average(classroom, step, average)
    return if rounded.nil?

    record = find_or_initialize_by(
      student_id: student.id,
      classroom_id: classroom.id,
      discipline_id: discipline_id,
      step_number: step.step_number.to_i,
      year: classroom.year.to_i
    )
    record.average = rounded
    record.source = SOURCE_IEDUCAR
    record.save!
    record.average.to_f
  end

  def self.remove_ieducar!(student:, classroom:, discipline:, step:)
    classroom = resolve_classroom(classroom)
    find_by(
      student_id: student.id,
      classroom_id: classroom.id,
      discipline_id: resolve_id(discipline),
      step_number: step.step_number.to_i,
      year: classroom.year.to_i,
      source: SOURCE_IEDUCAR
    )&.destroy
    nil
  end

  def self.ieducar_average(student:, classroom:, discipline:, step:)
    classroom = resolve_classroom(classroom)
    find_by(
      student_id: student.id,
      classroom_id: classroom.id,
      discipline_id: resolve_id(discipline),
      step_number: step.step_number.to_i,
      year: classroom.year.to_i,
      source: SOURCE_IEDUCAR
    )&.average&.to_f
  end

  def self.resolve_classroom(classroom)
    classroom.is_a?(Classroom) ? classroom : Classroom.find(classroom)
  end

  def self.resolve_id(record)
    record.respond_to?(:id) ? record.id : record
  end

  def self.round_average(classroom, step, average)
    ScoreRounder.new(classroom, RoundedAvaliations::NUMERICAL_EXAM, step).round(average.to_f)
  rescue StandardError
    average.to_f
  end

  private_class_method :resolve_classroom, :resolve_id, :round_average
end
