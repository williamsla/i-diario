# frozen_string_literal: true

class CreateStudentStepAverages < ActiveRecord::Migration[5.0]
  def change
    create_table :student_step_averages do |t|
      t.references :student, null: false, foreign_key: true, index: false
      t.references :classroom, null: false, foreign_key: true, index: false
      t.references :discipline, null: false, foreign_key: true, index: false
      t.integer :step_number, null: false
      t.integer :year, null: false
      t.decimal :average, precision: 8, scale: 3, null: false
      t.string :source, null: false, default: 'ieducar'
      t.timestamps
    end

    add_index :student_step_averages,
              [:student_id, :classroom_id, :discipline_id, :step_number, :year],
              unique: true,
              name: 'index_student_step_averages_on_step'
  end
end
