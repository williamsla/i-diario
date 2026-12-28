require 'rails_helper'

RSpec.describe LessonsBoard, type: :model do
  subject {
    build(
      :lessons_board
    )
  }

  describe 'associations' do
    it { expect(subject).to belong_to(:classrooms_grade) }
  end

  describe 'validations' do
    it { expect(subject).to validate_presence_of(:period) }
    it { expect(subject).to validate_presence_of(:classrooms_grade_id) }

    describe 'unicidade do período' do
      let(:classroom) { create(:classroom, year: 2026) }
      let(:classrooms_grade) { create(:classrooms_grade, classroom: classroom) }

      it 'impede dois quadros ativos da mesma série no mesmo período' do
        create(:lessons_board, classrooms_grade: classrooms_grade, period: Periods::MATUTINAL)
        duplicate = build(:lessons_board, classrooms_grade: classrooms_grade, period: Periods::MATUTINAL)

        expect(duplicate).not_to be_valid
        expect(duplicate.errors[:period]).to be_present
      end

      it 'permite o mesmo período quando o outro quadro está arquivado' do
        archived = create(:lessons_board, classrooms_grade: classrooms_grade, period: Periods::MATUTINAL)
        archived.discard

        expect(build(:lessons_board, classrooms_grade: classrooms_grade, period: Periods::MATUTINAL)).to be_valid
      end

      it 'permite alterar o período para um turno livre' do
        classroom.update!(period: Periods::VESPERTINE)
        board = create(:lessons_board, classrooms_grade: classrooms_grade, period: Periods::MATUTINAL)
        board.period = Periods::VESPERTINE

        expect(board).to be_valid
      end

      it 'impede alterar o período quando ele já é o turno da turma' do
        classroom.update!(period: Periods::MATUTINAL)
        board = create(:lessons_board, classrooms_grade: classrooms_grade, period: Periods::MATUTINAL)
        board.period = Periods::VESPERTINE

        expect(board).not_to be_valid
        expect(board.errors[:period]).to be_present
      end

      it 'permite alterar o período quando ele está diferente do turno da turma' do
        classroom.update!(period: Periods::VESPERTINE)
        board = create(:lessons_board, classrooms_grade: classrooms_grade, period: Periods::MATUTINAL)
        board.period = Periods::VESPERTINE

        expect(board).to be_valid
        expect(board.period_differs_from_classroom?).to be(true)
      end
    end
  end

  describe '.ids_covering_date' do
    let(:classroom) { create(:classroom, year: 2026) }
    let(:classrooms_grade) { create(:classrooms_grade, classroom: classroom) }
    let(:teacher_discipline_classroom) { create(:teacher_discipline_classroom, classroom: classroom, year: 2026) }
    let(:archive_date) { Date.new(2026, 7, 27) }
    let(:calendar) { instance_double(SchoolCalendar, first_day: Date.new(2026, 1, 1)) }

    before do
      allow_any_instance_of(CurrentSchoolCalendarFetcher).to receive(:fetch).and_return(calendar)
    end

    it 'usa o quadro arquivado até a data de arquivamento e o ativo depois dela' do
      archived = create(:lessons_board, classrooms_grade: classrooms_grade)
      archived_lesson = create(:lessons_board_lesson, lessons_board: archived, lesson_number: 1)
      create(
        :lessons_board_lesson_weekday,
        lessons_board_lesson: archived_lesson,
        teacher_discipline_classroom: teacher_discipline_classroom,
        weekday: 'monday'
      )
      archived.discard
      archived.update_column(:discarded_at, archive_date.end_of_day)

      active = create(:lessons_board, classrooms_grade: classrooms_grade)
      active_lesson = create(:lessons_board_lesson, lessons_board: active, lesson_number: 2)
      create(
        :lessons_board_lesson_weekday,
        lessons_board_lesson: active_lesson,
        teacher_discipline_classroom: teacher_discipline_classroom,
        weekday: 'wednesday'
      )

      expect(described_class.discarded_at_as_local_date(archived.reload.discarded_at)).to eq(archive_date)
      expect(described_class.ids_covering_date(classroom.id, archive_date)).to eq([archived.id])
      expect(described_class.ids_covering_date(classroom.id, archive_date + 1.day)).to eq([active.id])

      monday_allocations = described_class.allocations_on_date(
        classroom_id: classroom.id,
        date: archive_date,
        weekday: 'monday',
        discipline_id: teacher_discipline_classroom.discipline_id
      )
      expect(monday_allocations.map { |allocation| allocation.lessons_board_lesson.lesson_number }).to eq([1])

      later_monday = described_class.allocations_on_date(
        classroom_id: classroom.id,
        date: Date.new(2026, 8, 3),
        weekday: 'monday',
        discipline_id: teacher_discipline_classroom.discipline_id
      )
      expect(later_monday).to eq([])
    end
  end

  describe '#consolidate_duplicate_lessons!' do
    let(:classroom) { create(:classroom, year: 2026) }
    let(:classrooms_grade) { create(:classrooms_grade, classroom: classroom) }
    let(:board) { create(:lessons_board, classrooms_grade: classrooms_grade) }
    let(:wednesday_teacher) { create(:teacher_discipline_classroom, classroom: classroom, year: 2026) }
    let(:monday_teacher) { create(:teacher_discipline_classroom, classroom: classroom, year: 2026) }

    it 'junta o mesmo número de aula e mantém o professor preenchido em cada dia' do
      first_lesson = create(:lessons_board_lesson, lessons_board: board, lesson_number: 3)
      empty_monday = create(
        :lessons_board_lesson_weekday,
        lessons_board_lesson: first_lesson,
        weekday: 'monday',
        teacher_discipline_classroom: wednesday_teacher
      )
      empty_monday.update_column(:teacher_discipline_classroom_id, nil)
      create(
        :lessons_board_lesson_weekday,
        lessons_board_lesson: first_lesson,
        weekday: 'wednesday',
        teacher_discipline_classroom: wednesday_teacher
      )

      second_lesson = create(:lessons_board_lesson, lessons_board: board, lesson_number: 3)
      create(
        :lessons_board_lesson_weekday,
        lessons_board_lesson: second_lesson,
        weekday: 'monday',
        teacher_discipline_classroom: monday_teacher
      )
      create(:lessons_board_lesson, lessons_board: board, lesson_number: 4)

      board.consolidate_duplicate_lessons!

      expect(board.lessons_board_lessons.reload.order(:id).map(&:lesson_number)).to eq(%w[3 4])
      weekdays = board.lessons_board_lessons.find_by(lesson_number: 3).lessons_board_lesson_weekdays
      expect(weekdays.find_by(weekday: 'monday').teacher_discipline_classroom_id).to eq(monday_teacher.id)
      expect(weekdays.find_by(weekday: 'wednesday').teacher_discipline_classroom_id).to eq(wednesday_teacher.id)
      expect(LessonsBoardLesson.with_discarded.find(second_lesson.id)).to be_discarded
    end
  end

  describe '.merge_duplicate_lesson_attributes' do
    it 'preenche o dia vazio da primeira linha com o professor da linha repetida' do
      attributes = {
        'lessons_board_lessons_attributes' => {
          '0' => {
            'id' => '10',
            'lesson_number' => '3',
            'lessons_board_lesson_weekdays_attributes' => {
              '0' => { 'id' => '100', 'weekday' => 'monday', 'teacher_discipline_classroom_id' => '' },
              '1' => { 'id' => '101', 'weekday' => 'wednesday', 'teacher_discipline_classroom_id' => '55' }
            }
          },
          '1' => {
            'id' => '11',
            'lesson_number' => '3',
            'lessons_board_lesson_weekdays_attributes' => {
              '0' => { 'id' => '110', 'weekday' => 'monday', 'teacher_discipline_classroom_id' => '77' },
              '1' => { 'id' => '111', 'weekday' => 'wednesday', 'teacher_discipline_classroom_id' => '99' }
            }
          }
        }
      }

      merged, extra_ids = described_class.merge_duplicate_lesson_attributes(attributes)
      lessons = merged['lessons_board_lessons_attributes'].values
      days = lessons.first['lessons_board_lesson_weekdays_attributes'].values
      monday = days.find { |day| day['weekday'] == 'monday' }
      wednesday = days.find { |day| day['weekday'] == 'wednesday' }

      expect(lessons.size).to eq(1)
      expect(extra_ids).to eq(['11'])
      expect(monday['id']).to eq('100')
      expect(monday['teacher_discipline_classroom_id']).to eq('77')
      expect(wednesday['teacher_discipline_classroom_id']).to eq('55')
    end

    it 'mantém as aulas quando os atributos vêm de resource_params.to_h' do
      attributes = {
        'classrooms_grade_id' => '1',
        'period' => '2',
        'lessons_board_lessons_attributes' => {
          '0' => {
            'id' => '10',
            'lesson_number' => '4',
            'lessons_board_lesson_weekdays_attributes' => {
              '0' => { 'id' => '100', 'weekday' => 'friday', 'teacher_discipline_classroom_id' => '28181' }
            }
          }
        }
      }.with_indifferent_access

      merged, extra_ids = described_class.merge_duplicate_lesson_attributes(attributes)
      friday = merged['lessons_board_lessons_attributes']['0']['lessons_board_lesson_weekdays_attributes']['0']

      expect(extra_ids).to eq([])
      expect(merged['lessons_board_lessons_attributes']).to be_present
      expect(friday['id']).to eq('100')
      expect(friday['teacher_discipline_classroom_id']).to eq('28181')
    end
  end

  describe 'persistência do update com nested attributes' do
    it 'grava a troca de disciplina da sexta-feira depois do merge' do
      classroom = create(:classroom, year: 2026, period: Periods::VESPERTINE)
      classrooms_grade = create(:classrooms_grade, classroom: classroom)
      board = create(:lessons_board, classrooms_grade: classrooms_grade, period: Periods::VESPERTINE)
      lesson = create(:lessons_board_lesson, :with_five_weekdays, lessons_board: board, lesson_number: 4)
      friday = lesson.lessons_board_lesson_weekdays.find_by(weekday: 'friday')
      new_teacher = create(
        :teacher_discipline_classroom,
        classroom: classroom,
        grade: classrooms_grade.grade,
        year: 2026
      )

      weekdays_attributes = {}
      lesson.lessons_board_lesson_weekdays.order(:id).each_with_index do |weekday, index|
        teacher_id = weekday.weekday.to_s == 'friday' ? new_teacher.id.to_s : weekday.teacher_discipline_classroom_id.to_s
        weekdays_attributes[index.to_s] = {
          'id' => weekday.id.to_s,
          'weekday' => weekday.weekday.to_s,
          'teacher_discipline_classroom_id' => teacher_id
        }
      end

      attributes = {
        'classrooms_grade_id' => classrooms_grade.id.to_s,
        'period' => board.period.to_s,
        'lessons_board_lessons_attributes' => {
          '0' => {
            'id' => lesson.id.to_s,
            'lesson_number' => '4',
            '_destroy' => 'false',
            'lessons_board_lesson_weekdays_attributes' => weekdays_attributes
          }
        }
      }.with_indifferent_access

      merged, duplicate_lesson_ids = described_class.merge_duplicate_lesson_attributes(attributes)
      localized_board = described_class.with_discarded.find(board.id).localized
      localized_board.assign_attributes(merged)

      expect(duplicate_lesson_ids).to eq([])
      expect(localized_board.save).to eq(true)
      expect(friday.reload.teacher_discipline_classroom_id).to eq(new_teacher.id)
    end
  end
end
