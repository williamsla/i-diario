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
  end
end
