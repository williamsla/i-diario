# frozen_string_literal: true

# Conceito da etapa vindo do i-Educar. Não substitui o lançamento do professor.
class StudentStepConcept < ApplicationRecord
  SOURCE_IEDUCAR = 'ieducar'

  belongs_to :student
  belongs_to :classroom
  belongs_to :discipline

  validates :step_number, :year, :value, :source, presence: true

  def self.keep_ieducar!(student:, classroom:, discipline:, step:, value:)
    raw = value.to_s.strip
    return if raw.blank?

    classroom = resolve_classroom(classroom)
    record = find_or_initialize_by(
      student_id: student.id,
      classroom_id: classroom.id,
      discipline_id: resolve_id(discipline),
      step_number: step.step_number.to_i,
      year: classroom.year.to_i
    )
    record.value = raw
    record.source = SOURCE_IEDUCAR
    record.save!
    record.value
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

  def self.raw_for(student:, classroom:, discipline_id:, step:)
    classroom = resolve_classroom(classroom)
    find_by(
      student_id: student.id,
      classroom_id: classroom.id,
      discipline_id: discipline_id,
      step_number: step.step_number.to_i,
      year: classroom.year.to_i,
      source: SOURCE_IEDUCAR
    )&.value
  end

  def self.resolve_classroom(classroom)
    classroom.is_a?(Classroom) ? classroom : Classroom.find(classroom)
  end

  def self.resolve_id(record)
    record.respond_to?(:id) ? record.id : record
  end

  private_class_method :resolve_classroom, :resolve_id
end
